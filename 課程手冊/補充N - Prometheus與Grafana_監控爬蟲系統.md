# 補充N - Prometheus 與 Grafana：監控爬蟲系統

> 本章是選讀章節。前置：第 7 章（RabbitMQ 與 Flower 的介面、排錯 SOP）、第 13 章（全系統用 Docker Compose 啟動）。全部在本機執行，不需要雲端帳號。
>
> 第 7 章的排錯 SOP 是「出事之後，一個介面一個介面打開來看」。它有兩個限制：要有人去看，才會知道出事；而且只看得到現在，看不到昨天半夜發生了什麼。本章補上這兩塊：**Prometheus 定時把系統的數字收下來存著，Grafana 把數字畫成圖，並在超過門檻時發出告警**。

## 本章用到的工具與服務

| 工具／服務 | 類型 | 在本章做什麼 |
|-----------|------|-------------|
| Prometheus | 開源監控系統 | 每 15 秒收一次數字，存成時間序列，提供查詢語言 PromQL |
| Grafana | 開源視覺化平台 | 查詢 Prometheus，畫成 Dashboard，執行告警規則 |
| node-exporter | Prometheus 的 exporter | 提供主機的 CPU、記憶體、磁碟數字 |
| cAdvisor | Google 開源的 exporter | 提供每個容器的 CPU、記憶體數字 |
| RabbitMQ、Flower | 課程既有服務 | 兩者都內建 Prometheus 格式的數字，不必另外安裝 |

## 做完這一章你會

1. 說得出 Flower、Metabase、Grafana 各自回答什麼問題
2. 解釋 Prometheus 的 Pull 模型，以及 target、scrape、exporter 三個詞
3. 讀懂 `prometheus.yml`，並新增一個監控對象
4. 分清楚 counter、gauge、histogram，寫出五種常用的 PromQL
5. 在 Grafana 建一個監控爬蟲系統的 Dashboard
6. 設一條「佇列堆積」告警，停掉 worker 觸發它，再看它恢復
7. 說得出哪些狀況值得發告警，哪些只需要畫在圖上

---

## 先搞懂

### 課程裡已經有的介面，少了什麼

| 你想知道的事 | 現有的介面 | 夠不夠 |
|-------------|-----------|--------|
| 這個任務成功還是失敗 | Flower | 夠 |
| 佇列現在有幾則訊息 | RabbitMQ 管理介面 | 夠，但要自己打開看 |
| 昨晚三點佇列堆了多少 | RabbitMQ 管理介面 | 不夠，只保留短時間的走勢 |
| 哪個容器的記憶體一直增加 | `docker stats` | 不夠，只有當下的數字 |
| 磁碟還能撐多久 | `df -h` | 不夠，看不出增加的速度 |
| worker 停了，有人通知我 | 沒有 | 沒有 |

缺的是三件事：**歷史、跨服務放在一起看、主動通知**。

### 三種 Dashboard 各看什麼

第 8 章的選型表寫過「看系統監控用 Grafana」，差別在資料的性質：

| | Metabase（第 8 章） | Flower（第 7 章） | Grafana（本章） |
|---|---|---|---|
| 看的對象 | 業務資料：股價、成交量 | 單一任務的結果 | 系統狀態：佇列、容器、主機 |
| 資料來源 | MySQL | Celery 事件 | Prometheus |
| 典型問題 | 2330 這個月的走勢如何 | 這個任務為什麼失敗 | worker 處理得完嗎、記憶體夠嗎 |
| 主要使用者 | 分析人員、主管 | 正在除錯的工程師 | 維護系統的工程師 |
| 更新頻率 | 每天或每小時 | 即時 | 每 15 秒 |

三者並存，不互相取代。Grafana 告訴你「失敗變多了」，接著還是回到 Flower 看是哪個任務、什麼錯誤。

### Prometheus 是什麼

Prometheus 是開源的監控系統，2012 年起由 SoundCloud 的工程師開發，2016 年加入 CNCF（Cloud Native Computing Foundation，管理 Kubernetes 的基金會），是繼 Kubernetes 之後的第二個專案。Docker 與 Kubernetes 環境的監控大多採用它，許多軟體也直接內建它的格式，本章的 RabbitMQ 與 Flower 就是。

它一個程式做三件事：**定時收數字、存起來、提供查詢**。

| 組成 | 作用 | 本章 |
|------|------|------|
| Prometheus Server | 收集、儲存、回答查詢 | 使用 |
| TSDB（時間序列資料庫） | 內建的儲存，專門存「時間＋數值」 | 使用，不用另外安裝 |
| PromQL | 查詢語言 | Part C |
| Exporter | 替不支援的系統提供數字 | node-exporter、cAdvisor |
| Alertmanager | 告警的分組、去重複、發送 | 不使用，改用 Grafana 的告警 |
| Pushgateway | 給執行完就結束的短程式暫存數字 | 不使用 |

為什麼不把這些數字存進 MySQL？兩者的用途不同：

| | MySQL | Prometheus |
|---|---|---|
| 存什麼 | 一筆筆要精確保存的紀錄 | 每隔幾秒一個的數值 |
| 會修改舊資料嗎 | 會 | 不會，只往後加，過期刪除 |
| 典型查詢 | 2330 在 6 月 3 日的收盤價 | 過去一小時每分鐘的變化速度 |
| 能接受漏掉一筆嗎 | 不能 | 可以，趨勢仍然正確 |

所以 Prometheus **不適合**拿來計費、對帳或存股價，也不存 log。log 要另外用 Loki 或 Elasticsearch 這類工具。

### Grafana 是什麼

Grafana 是開源的視覺化平台，2014 年推出，由 Grafana Labs 維護。它**本身不存監控數字**，每次打開畫面都是即時去資料來源查詢再畫圖。

| 功能 | 說明 | 本章 |
|------|------|------|
| Data source | 要查詢的對象。除了 Prometheus，也能接 MySQL、BigQuery、Loki、Cloud Monitoring | D-2 |
| Panel | 一張圖，由一或多個查詢組成 | D-3 |
| Dashboard | 一頁多個 panel，共用時間範圍 | D-4 |
| Alerting | 定時執行查詢，符合條件就通知 | Part E |
| Provisioning | 用檔案設定以上項目，可以進 git | D-2、D-5 |

Prometheus 自己也有查詢頁面，差別是它一次看一個查詢，適合測試語法；Grafana 可以把多張圖排在一起、保存、分享、設告警。

### 為什麼常一起用，還有哪些選擇

兩者分工清楚：Prometheus 收與存，Grafana 看與通知。它們是各自獨立的專案，可以單獨替換。

| 方案 | 特點 | 適合 |
|------|------|------|
| **Prometheus＋Grafana** | 開源、可以監控任何提供數字的服務，要自己維護 | 自架系統、容器環境 |
| **Cloud Monitoring、CloudWatch** | 雲端平台內建，機器層免安裝 | 系統都在同一個雲端平台 |
| **Datadog、New Relic** | 付費服務，指標、log、追蹤整合在一起 | 有預算、不想維護監控系統的公司 |
| **Zabbix** | 歷史較久，以主機與網路設備為主 | 機房、傳統主機環境 |
| **Netdata** | 安裝後立即有單機的詳細圖表 | 快速查看單一主機 |

> 監控領域常把資料分成三類：**metrics**（數字，本章）、**logs**（文字紀錄）、**traces**（一個請求經過哪些服務）。數字用來發現有問題，log 用來查原因，trace 用來找出慢在哪一段。

### Prometheus 怎麼收數字：Pull 模型

服務不會把數字送給 Prometheus，而是 Prometheus 定時去各個服務**拿**：

```
                          每 15 秒 GET /metrics
              ┌──────────────┬──────────────┬──────────────┐
              ▼              ▼              ▼              ▼
┌────────────────┐  ┌──────────────┐  ┌──────────┐  ┌──────────┐
│ node-exporter  │  │   cAdvisor   │  │ RabbitMQ │  │  Flower  │
│ :9100 主機      │  │ :8080 容器    │  │ :15692   │  │ :5555    │
└────────────────┘  └──────────────┘  └──────────┘  └──────────┘
              ▲              ▲              ▲              ▲
              └──────────────┴──────┬───────┴──────────────┘
                                    │
                           ┌────────┴────────┐
                           │   Prometheus    │ :9090  存成時間序列
                           └────────▲────────┘
                                    │ PromQL 查詢
                           ┌────────┴────────┐
                           │     Grafana     │ :3001  畫圖、判斷告警
                           └─────────────────┘
```

| 名詞 | 意思 |
|------|------|
| **target** | 一個監控對象，寫成 `主機:port` |
| **scrape** | 去 target 拿一次數字。間隔由 `scrape_interval` 決定 |
| **exporter** | 把某個系統的狀態轉成 Prometheus 格式的小程式。MySQL、Linux 主機本身不提供這種格式，所以要透過 exporter |
| **job** | 一組同類的 target，例如五台主機都屬於 `node` |

用拿的有一個直接的好處：**拿不到，本身就是訊號**。Prometheus 會替每個 target 記一個叫 `up` 的數字，拿到是 1、拿不到是 0。如果改成由服務主動送，服務停掉時只是沒有新資料，分不出是「沒事可報」還是「已經停了」。

### 一筆數字長什麼樣子

target 的 `/metrics` 是純文字，一行一個數字：

```
rabbitmq_detailed_queue_messages_ready{vhost="/",queue="twse"} 40
└──────────── 指標名稱 ──────────────┘└────── 標籤 ───────┘ └值┘
```

- **指標名稱**說明量的是什麼
- **標籤（label）**說明是哪一個。同一個指標，`queue="twse"` 與 `queue="tpex"` 是兩條獨立的時間序列
- Prometheus 收下時會加上時間，以及 `job`、`instance` 兩個標籤

標籤的值要是**有限的幾種**：佇列名稱、容器名稱、worker 名稱都適合。股票代號有上千種、任務 ID 每次都不同，把它們放進標籤，時間序列的數量會跟著增加，吃掉記憶體。要查單一任務用 Flower 或 log。

### 指標的三種類型

| 類型 | 特性 | 例子 | 怎麼用 |
|------|------|------|--------|
| **gauge** | 可以上升也可以下降 | 佇列訊息數、記憶體用量 | 直接看值 |
| **counter** | 只增加，服務重啟時歸零 | 完成的任務總數、CPU 累計秒數 | 看增加的速度，套 `rate()` |
| **histogram** | 把數值分到多個區間計數 | 任務耗時 | 算百分位數，用 `histogram_quantile()` |

最常見的錯誤是把 counter 直接畫出來：得到的是一條一直往上的線，看不出系統現在忙不忙。

---

## 這一章會用到的檔案

| 檔案 | 角色 |
|------|------|
| `docker-compose-monitoring.yml` | 四個監控容器 |
| `monitoring/prometheus/prometheus.yml` | 要監控哪些對象、多久收一次 |
| `monitoring/grafana/provisioning/` | Grafana 啟動時自動載入的設定：資料來源與 Dashboard 位置 |
| `monitoring/grafana/dashboards/stock-crawler.json` | Dashboard 完成版 |
| `crawler/producer_monitoring_demo.py` | 送一批假任務，讓圖表有變化可看 |

---

## 一步一步

### Part A：起爬蟲系統與 Prometheus

**A-1 起爬蟲系統**

用第 7 章的六個服務就夠，不需要整套 13 個容器：

```bash
docker compose -f docker-compose-local.yml up -d --build rabbitmq flower mysql phpmyadmin worker_twse worker_tpex
docker logs crawler_twse 2>&1 | grep ready
```

沒有輸出的話，等半分鐘再執行一次：容器啟動之後，worker 還要載入程式並連上 RabbitMQ 才會印出 `ready`。

> **記憶體**：爬蟲加監控共十個容器，Docker 至少分 4 GB。Mac 與 Windows 在 Docker Desktop 的 **Settings → Resources** 查看；分配太少時，Grafana 的頁面會長時間停在 Loading。
>
> 記憶體有 8 GB 以上，改用第 13 章的 `docker-compose-all.yml` 也可以，後面的步驟相同。

**A-2 看懂 compose 的第一段**

打開 `docker-compose-monitoring.yml`：

```yaml
services:
  prometheus:
    image: prom/prometheus:v3.13.7
    container_name: prometheus
    restart: unless-stopped
    ports:
      - "9090:9090"
    volumes:
      - ./monitoring/prometheus/prometheus.yml:/etc/prometheus/prometheus.yml:ro
      - prometheus-data:/prometheus
```

- 設定檔用掛載的，改完重啟容器就生效，不必重新 build
- 收到的數字放在 volume `prometheus-data`，容器重建後還在。預設保留 15 天，過期自動刪除

監控放在獨立的 compose 檔，爬蟲系統不依賴它：監控停了，爬蟲照跑。兩個檔案放在同一個資料夾，Compose 會用資料夾名稱當專案名稱，所以**兩邊的容器在同一個網路**，Prometheus 可以直接用 `rabbitmq`、`flower` 這些服務名稱連線。

**A-3 只起 Prometheus**

```bash
docker compose -f docker-compose-monitoring.yml up -d prometheus
```

會出現一行 `Found orphan containers` 警告。Compose 看到同一個專案裡有這個檔案沒寫到的容器（爬蟲那幾個），所以提醒一聲，屬於正常現象。**不要照提示加 `--remove-orphans`**，那會把爬蟲的容器刪掉。

打開 http://localhost:9090 ，上方選單 **Status → Target health**：

| job | 狀態 | 原因 |
|-----|------|------|
| prometheus | UP | 它也監控自己 |
| rabbitmq、rabbitmq-queues | UP | RabbitMQ 已經在跑 |
| flower | UP | Flower 已經在跑 |
| node、cadvisor | **DOWN** | 容器還沒啟動 |

兩個 DOWN 是預期的結果，Part B 會處理。回到 **Query** 頁，輸入 `up` 按 Execute，看到的是同一件事：四個 1、兩個 0。

**A-4 讀懂 prometheus.yml**

```yaml
global:
  scrape_interval: 15s

scrape_configs:
  - job_name: prometheus
    static_configs:
      - targets: ["localhost:9090"]

  - job_name: node
    static_configs:
      - targets: ["node-exporter:9100"]
```

每個 job 三行：取名字、列出位址，其餘用預設值。預設的網址路徑是 `/metrics`，所以 `node-exporter:9100` 實際會去拿 `http://node-exporter:9100/metrics`。

第一個 job 寫 `localhost`，是因為 Prometheus 監控的是自己這個容器。其他 job 都要寫服務名稱，寫成 `localhost` 會連回 Prometheus 容器自己。

RabbitMQ 有兩個 job：

```yaml
  - job_name: rabbitmq
    static_configs:
      - targets: ["rabbitmq:15692"]

  # 每條佇列各自的數字要走另一個網址
  - job_name: rabbitmq-queues
    metrics_path: /metrics/detailed
    params:
      family: ["queue_coarse_metrics", "queue_consumer_count"]
    static_configs:
      - targets: ["rabbitmq:15692"]
```

| job | 拿到的數字 | 指標開頭 |
|-----|-----------|---------|
| `rabbitmq` | 整台 RabbitMQ 的加總，不分佇列 | `rabbitmq_` |
| `rabbitmq-queues` | 每條佇列各自的訊息數與 worker 數 | `rabbitmq_detailed_` |

RabbitMQ 預設只給加總，因為正式環境可能有上萬條佇列，逐條輸出的負擔很大。本課要分開看 `twse` 與 `tpex`，所以用 `family` 參數指定要哪兩類明細。

15692 是 RabbitMQ 專門給 Prometheus 用的 port，跟管理介面的 15672 不同。課程的 compose 沒有把它對外開放，而 Prometheus 在同一個網路裡，仍然連得到。

### Part B：主機與容器的數字

**B-1 起兩個 exporter**

```bash
docker compose -f docker-compose-monitoring.yml up -d node-exporter cadvisor
```

等 30 秒，**Target health** 頁面六個 job 都是 UP。

| | node-exporter | cAdvisor |
|---|---|---|
| 量的範圍 | 整台主機 | 每一個容器 |
| 資料從哪來 | 主機的 `/proc`、`/sys` | Docker 與 cgroup（Linux 用來限制與統計容器資源的機制） |
| 指標開頭 | `node_` | `container_` |
| 回答的問題 | 主機還有餘裕嗎 | 是哪個容器用掉的 |

兩個都要：只看主機，知道記憶體快滿，但不知道是誰；只看容器，看不到作業系統與磁碟的狀況。

> **Mac 與 Windows 的差別**：Docker 在這兩個系統上是跑在一台 Linux 虛擬機裡，所以 node-exporter 量到的是**那台虛擬機**，不是你的筆電。總記憶體會等於你分配給 Docker 的大小。部署到第 14 章的 GCE VM 之後，量到的就是那台 VM 本身。

**B-2 為什麼 cAdvisor 要掛這麼多目錄**

節錄 compose 檔裡的這一段：

```yaml
  cadvisor:
    image: ghcr.io/google/cadvisor:0.62.0
    privileged: true
    volumes:
      - /:/rootfs:ro
      - /var/run:/var/run:ro
      - /sys:/sys:ro
      - /var/lib/docker/:/var/lib/docker:ro
```

容器預設看不到主機與其他容器，而 cAdvisor 的工作就是看它們，所以要把相關目錄掛進去。`:ro` 是唯讀。

`privileged: true` 給的權限很大，`/var/run` 裡的 Docker socket 也等同於控制整台主機的 Docker（第 7 章的 Portainer 用的是同一個 socket）。因此這個 compose **沒有替 cAdvisor 與 node-exporter 開對外的 port**，只有同一個網路裡的 Prometheus 連得到。

**B-3 確認有資料**

在 Prometheus 的 **Query** 頁執行：

```promql
container_memory_working_set_bytes{name="mysql"}
```

> ✅ 回傳一列，數值是 MySQL 容器目前使用的記憶體，單位是 byte。
>
> 沒有結果的話，先看〈排錯〉表的「查 `container_` 沒有資料」。

### Part C：PromQL——五種查詢就夠用

以下都在 Prometheus 的 **Query** 頁執行。**Table** 分頁看目前的值，**Graph** 分頁看走勢。

先送一批假任務，讓數字有變化。`crawler/producer_monitoring_demo.py` 把第 1 章的假任務（每個睡 1～10 秒）送進 `twse` 佇列，不會呼叫 FinMind，也不寫資料庫：

```bash
uv run crawler/producer_monitoring_demo.py 60
```

**① 選出想要的序列**

```promql
rabbitmq_detailed_queue_messages_ready{queue=~"twse|tpex"}
```

大括號是篩選條件。`=` 是完全相等，`!=` 是不等於，`=~` 是符合正規表示式。這裡篩掉的是 Celery 與 Flower 自己建立的內部佇列。

**② counter 換成速度：`rate()`**

直接查總數：

```promql
flower_events_total{type="task-succeeded"}
```

在 Graph 分頁看到的是只會往上的線。換成速度：

```promql
rate(flower_events_total{type="task-succeeded"}[2m]) * 60
```

- `[2m]` 表示取最近兩分鐘的資料
- `rate()` 算出**每秒**平均增加多少，乘以 60 就是每分鐘
- 服務重啟造成的歸零，`rate()` 會自動處理，不會算成負數

> 時間範圍至少要取 `scrape_interval` 的四倍。15 秒收一次，就從 `[1m]` 起跳；取太短，範圍裡不足兩個點，算不出速度，圖上是空的。

**③ 合併：`sum by`**

```promql
sum by (worker) (rate(flower_events_total{type="task-succeeded"}[2m])) * 60
```

`sum by (worker)` 跟 SQL 的 `GROUP BY worker` 是同一件事：只保留 `worker` 標籤，其餘加總。**先 `rate` 再 `sum`**，順序不能相反：先加總的話，其中一個 worker 重啟歸零會被算進總和，速度就不準。

**④ 換算成百分比**

```promql
100 - avg(rate(node_cpu_seconds_total{mode="idle"}[2m])) * 100
```

`node_cpu_seconds_total` 記錄每顆 CPU 在各種狀態下累計的秒數。`idle` 是閒置，它的 `rate` 是「每秒有多少比例在閒置」。用 100 減掉，得到使用率。

磁碟使用率也是同一種寫法，gauge 不需要 `rate`：

```promql
100 - node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"} * 100
```

**⑤ 百分位數：`histogram_quantile()`**

```promql
histogram_quantile(0.95, sum by (le, task) (rate(flower_task_runtime_seconds_bucket[5m])))
```

結果是任務耗時的 **p95**：95% 的任務在這個秒數以內完成。

監控耗時通常看 p95 而不看平均。100 個任務裡有 90 個跑 1 秒、10 個跑 60 秒，平均是 6.9 秒，這個數字沒有描述到任何一群任務；p95 是 60 秒，直接指出有一批很慢。

`le` 是 histogram 的區間上限（less than or equal），合併時一定要保留，少了它就算不出結果。

### Part D：Grafana——把查詢變成 Dashboard

**D-1 啟動與登入**

```bash
docker compose -f docker-compose-monitoring.yml up -d grafana
```

打開 http://localhost:3001 ，帳號密碼都是 `admin`，要求改密碼時可以按 Skip。

> Grafana 預設的 port 是 3000，跟 Metabase 相同，所以對外改成 3001。

**D-2 資料來源已經接好了**

左側 **Connections → Data sources**，清單裡已經有 Prometheus。它來自 `monitoring/grafana/provisioning/datasources/prometheus.yml`：

```yaml
apiVersion: 1

datasources:
  - name: Prometheus
    uid: prometheus
    type: prometheus
    access: proxy
    url: http://prometheus:9090
    isDefault: true
```

Grafana 啟動時會讀這個資料夾，把資料來源建好，這個機制叫 **provisioning**。好處是刪掉容器與 volume 重來，設定還在，因為它在 git 裡。

`url` 寫服務名稱而不是 `localhost`，理由跟 `prometheus.yml` 相同：是 Grafana 容器去連 Prometheus 容器，不是你的瀏覽器去連。

**D-3 建第一個 panel：佇列堆積數**

1. 左側 **Dashboards → New → New dashboard**，在右側的 **Add** 區按 **Panel**，畫面上出現一個空的 panel，按裡面的 **Configure visualization** 進入編輯畫面
2. 下方查詢區的資料來源已經是 Prometheus。把 **Builder** 切成 **Code**，貼上：

   ```promql
   rabbitmq_detailed_queue_messages_ready{queue=~"twse|tpex"}
   ```

3. 按 **Run queries**，右側 **Suggestions** 列出適合這份資料的圖，選 **Time series**
4. 展開查詢下方的 **Options**，**Legend** 選 Custom，填 `{{queue}}`，圖例就只顯示佇列名稱
5. 右側 **Panel options** 的 **Title** 填 `佇列堆積數`
6. 按右上角 **Save**，Dashboard 命名為 `我的爬蟲監控`

![Panel 編輯畫面：左下是查詢，Legend 設為佇列名稱；右側是 Panel options](images/chN/panel-editor.png)

> Grafana 每次改版，按鈕的位置與名稱會調整。本章依 compose 檔指定的 13.4 版撰寫；找不到按鈕時，先確認版本是否相同。

右上角把時間範圍設成 **Last 15 minutes**，自動更新設成 **15s**，再送一次任務：

```bash
uv run crawler/producer_monitoring_demo.py 60
```

> ✅ `twse` 的線上升後回到 0，`tpex` 維持在 0。
>
> 下降的速度依電腦的 CPU 數而定：worker 的併發數預設等於 CPU 數，CPU 越少，同時執行的任務越少，線下降得越慢。
>
> 另外，worker 會一次預先領走多個任務（Celery 預設是併發數的四倍），領走的訊息從 Ready 變成 Unacked。所以 **Ready 是 0 不代表做完了**，只代表都有人領了。這跟第 7 章讀 Ready／Unacked 的方法相同。

**D-4 再加三個 panel**

重複 D-3 的步驟：

| Title | 查詢 | Legend | Unit |
|-------|------|--------|------|
| 每分鐘完成任務數 | `sum by (worker) (rate(flower_events_total{type="task-succeeded"}[2m])) * 60` | `{{worker}}` | 不用設 |
| 任務耗時 p95 | `histogram_quantile(0.95, sum by (le, task) (rate(flower_task_runtime_seconds_bucket[5m])))` | `{{task}}` | Time → seconds (s) |
| 容器記憶體 | `container_memory_working_set_bytes{name!=""}` | `{{name}}` | Data → bytes (IEC) |

**Unit** 在右側 **Standard options** 裡。設了單位，Grafana 會自動換算，`412000000` 會顯示成 `393 MiB`。

四個 panel 放在一起，回答的是一串連續的問題：任務有沒有堆積 → 處理速度多快 → 單一任務變慢了嗎 → 資源夠不夠。

**D-5 對照完成版**

左側 **Dashboards**，資料夾「完成版」裡有一個 `股票爬蟲系統監控`，是 repo 附的 11 個 panel，由 `provisioning/dashboards/dashboards.yml` 自動載入。比你做的多了這幾個：

| panel | 為什麼放 |
|-------|---------|
| 佇列的 worker 數 | 變成 0 時整塊變紅。佇列有沒有人在聽，比堆積數更早看出問題 |
| 監控對象是否抓得到 | 就是 `up`。監控本身也要被監控 |
| 最近 15 分鐘失敗與重試 | 對應第 4 章的 retry |
| 主機 CPU、可用記憶體、磁碟使用率 | 三個主機層的基本項目 |

完成版由檔案載入，在畫面上修改後無法直接儲存。要改就另存一份，或匯出 JSON 蓋掉 repo 裡的檔案再重啟 Grafana。

**D-6 使用社群做好的 Dashboard**

[Grafana 官網](https://grafana.com/grafana/dashboards/)有大量別人分享的 Dashboard，用 ID 匯入：**Dashboards → New → Import dashboard**，輸入 ID，按 Load，資料來源選 Prometheus。

| ID | 名稱 | 內容 | 需要的 job |
|----|------|------|-----------|
| `1860` | Node Exporter Full | 主機的完整指標 | `node` |
| `10991` | RabbitMQ-Overview | RabbitMQ 官方版，連線、訊息流量、記憶體 | `rabbitmq` |

兩者的取捨：社群版項目齊全，適合深入調查；自己做的只放你會看的那幾項，適合每天掃一眼。`1860` 有上百個圖，平常不需要全部看。

### Part E：告警——不用一直盯著圖

**E-1 告警規則的四個部分**

| 部分 | 意思 | 本例 |
|------|------|------|
| 查詢 | 看哪個數字 | 每條佇列的 Ready 數 |
| 條件 | 超過多少算異常 | 大於 20 |
| 持續時間（pending period） | 要持續多久才算數 | 1 分鐘 |
| 通知對象（contact point） | 通知誰 | 先用預設值 |

**持續時間**用來過濾短暫的尖峰。每次 producer 送出一批任務，佇列都會瞬間升高再降下來，這是正常的。沒有設持續時間，每次送任務都會收到告警。

**E-2 建立規則**

左側 **Alerting → Alert rules → New alert rule**：

1. **名稱**：`佇列堆積`
2. **查詢與條件**：資料來源 Prometheus，切到 Code，貼上：

   ```promql
   sum by (queue) (rabbitmq_detailed_queue_messages_ready{queue=~"twse|tpex"})
   ```

   **Alert condition** 設成 **WHEN QUERY IS ABOVE** `20`，按 **Preview alert rule condition**，確認兩條佇列都是 Normal
3. **資料夾**：按 **New folder**，新增 `爬蟲系統`。要先選好資料夾，下一步的按鈕才能按
4. **評估行為**：按 **New evaluation group**，名稱 `queue`，interval 選 `30s`；**pending period** 選 `1m`
5. **通知**：**Contact point** 選預設的 `empty`。它沒有設定任何通知管道，所以不會送出訊息，狀態仍然會變化
6. **Summary** 填 `{{ $labels.queue }} 佇列堆積，檢查 worker 是否正常`
7. 按 **Save**

一條規則會替每條佇列各自判斷：`twse` 觸發時，`tpex` 仍然是 Normal。這是 `sum by (queue)` 保留了標籤的結果。

**E-3 觸發它：停掉 worker**

```bash
docker stop crawler_twse
uv run crawler/producer_monitoring_demo.py 60
```

同時開著 Alert rules 與你的 Dashboard，會依序看到：

| 時間 | Dashboard | 告警狀態 |
|------|-----------|---------|
| 停掉 worker 後 | `twse` 的 worker 數變成 0 | Normal |
| 送出任務後 | 佇列堆積數升到 60，不下降 | Normal → **Pending** |
| 再過約 1 分鐘 | 維持 60；每分鐘完成數降到 0 | **Firing** |

點進規則的 **Instances** 分頁，兩條佇列的狀態分開列出：

![規則是 Firing；twse 是 Alerting，tpex 是 Normal](images/chN/alert-firing.png)

**E-4 恢復**

```bash
docker start crawler_twse
```

堆積數下降到 20 以下之後，告警回到 Normal。

> CPU 少的電腦，worker 正常運作時消化 60 個任務也可能超過 1 分鐘，告警同樣會觸發。這表示門檻對這台電腦太低。門檻與持續時間要依平常的量調整：先在圖上看正常的一批任務要多久消化完，持續時間設得比它長。

整段過程留在圖上：什麼時候開始堆積、堆了多少、花多久消化完，之後都查得到。

這跟第 13 章練習 3 的故障演練是同一件事。那時是你去查出症狀；現在是系統告訴你。

**E-5（選做）通知送到 Discord**

1. Discord 開一個測試用的伺服器或頻道：**編輯頻道 → 整合 → Webhook → 新增 Webhook → 複製網址**
2. Grafana **Alerting → Notification configuration**，在 **Contact points** 分頁按 **New contact point**，名稱 `discord`，**Integration** 選 Discord，貼上網址
3. 按 **Test** 送一則測試訊息，頻道收到後儲存
4. 回到 `佇列堆積` 規則，把 contact point 改成 `discord`
5. 重做 E-3、E-4，頻道會收到兩則：一則 Firing、一則 Resolved

> **Webhook 網址等同於密碼**：拿到的人都能在那個頻道發文。不要寫進 repo、不要截圖分享；外洩時到 Discord 刪掉重建。

---

## 該對什麼發告警

圖可以多放，告警要少。收到之後不需要做任何事的告警，多收幾次就沒有人看了，真正出事的那一則也會一起被略過。判斷的方法是問：**收到這則通知，我現在要做什麼？** 答不出來，就只畫在圖上。

| 狀況 | 查詢 | 條件 | 建議 |
|------|------|------|------|
| 佇列沒有 worker | `rabbitmq_detailed_queue_consumers`，篩選方式同 E-2 | 小於 1，持續 2 分鐘 | 告警。任務一定不會被處理 |
| 佇列持續堆積 | E-2 的查詢 | 依平常的量決定 | 告警 |
| 監控對象拿不到 | `up` | 小於 1，持續 2 分鐘 | 告警。可能是服務停了 |
| 磁碟快滿 | Part C 的磁碟查詢 | 大於 85 | 告警。滿了之後 MySQL 無法寫入 |
| 任務失敗變多 | `sum(increase(flower_events_total{type="task-failed"}[15m])) or vector(0)` | 依平常的量決定 | 告警 |
| CPU 很高 | Part C 的 CPU 查詢 | — | 畫圖。爬蟲忙的時候 CPU 高是正常的 |
| 單一任務重試 | `type="task-retried"` | — | 畫圖。retry 就是設計來處理偶發失敗的 |

`or vector(0)` 的作用是補 0：還沒有任何任務失敗過時，這個指標不存在，查詢會是空的，補上之後結果是 0。

**查不到資料，不等於沒有問題。** RabbitMQ 整個停掉時，佇列的數字會消失，「大於 20」這個條件不會成立。Grafana 對這種情況有另一個狀態 **No Data**，在規則的 **Configure no data and error handling** 設定。同時配一條 `up` 小於 1 的規則，兩邊互補。

---

## 補充：加一個監控對象——MySQL

新增監控對象的步驟固定是三個：起 exporter、在 `prometheus.yml` 加 job、重啟 Prometheus。以 MySQL 為例。

**① 建立監控專用的帳號**，只給讀取狀態需要的權限，不用 root：

```bash
docker exec -i mysql mysql -uroot -p1234 <<'SQL'
CREATE USER IF NOT EXISTS 'exporter'@'%' IDENTIFIED BY 'exporter1234' WITH MAX_USER_CONNECTIONS 3;
GRANT PROCESS, REPLICATION CLIENT, SELECT ON *.* TO 'exporter'@'%';
SQL
```

**② `docker-compose-monitoring.yml` 的 `services` 底下加**：

```yaml
  mysqld-exporter:
    image: prom/mysqld-exporter:v0.21.0
    container_name: mysqld-exporter
    restart: unless-stopped
    command:
      - --mysqld.address=mysql:3306
      - --mysqld.username=exporter
    environment:
      MYSQLD_EXPORTER_PASSWORD: exporter1234
```

**③ `prometheus.yml` 加一個 job**：

```yaml
  - job_name: mysql
    static_configs:
      - targets: ["mysqld-exporter:9104"]
```

套用：

```bash
docker compose -f docker-compose-monitoring.yml up -d mysqld-exporter
docker compose -f docker-compose-monitoring.yml restart prometheus
```

常用的三個數字：

```promql
mysql_up                                    # exporter 連得上 MySQL 嗎
mysql_global_status_threads_connected       # 目前的連線數
rate(mysql_global_status_queries[2m])       # 每秒查詢數
```

`up{job="mysql"}` 與 `mysql_up` 是兩件事：前者是 Prometheus 連得上 exporter，後者是 exporter 連得上 MySQL。MySQL 停掉時，前者還是 1，後者變成 0。

---

## 補充：搬到第 14 章的 VM 上

設定檔不用改，同樣兩條 `docker compose up -d`。要注意三件事：

**① 不要把 9090 與 3001 開放給所有人。** Prometheus 沒有登入機制，連得到就看得到全部資料。用 SSH 通道最簡單，不必改防火牆。在你自己的電腦執行：

```bash
gcloud compute ssh stock-crawler-vm --zone=asia-east1-b -- -L 3001:localhost:3001 -L 9090:localhost:9090
```

連線期間，在自己的瀏覽器打開 http://localhost:3001 ，看到的就是 VM 上的 Grafana。執行前先停掉本機的監控，否則 port 會衝突。

**② 換掉 Grafana 的預設密碼。** 在 VM 的 `.env` 加 `GRAFANA_ADMIN_PASSWORD=你的密碼`，要在**第一次啟動之前**設好。這個變數只在建立帳號時使用，之後要改密碼，在 Grafana 畫面上改。

**③ 監控放在被監控的機器上，機器停了就收不到告警。** 練習時沒有關係；正式環境會把監控放在另一台機器，或使用雲端的服務：

| | 自架 Prometheus＋Grafana | GCP Cloud Monitoring |
|---|---|---|
| 機器的 CPU、磁碟 | 要裝 node-exporter | CPU 內建；記憶體與磁碟使用率要裝 Ops Agent |
| 佇列、任務的數字 | 可以，本章的做法 | 要另外設定 |
| 維護 | 自己負責 | Google 負責 |
| 換一個雲端平台 | 設定檔照用 | 要重做 |

---

## 收工

只停監控，爬蟲系統繼續跑：

```bash
docker compose -f docker-compose-monitoring.yml down
```

最後會提示網路還在使用中、無法移除，因為爬蟲的容器還在同一個網路裡，屬於正常現象。

收到的數字、自己建的 Dashboard 與告警規則都在 volume 裡，下次啟動還在。連資料一起刪除要加 `-v`：

```bash
docker compose -f docker-compose-monitoring.yml down -v
```

爬蟲系統的收工方式不變：

```bash
docker compose -f docker-compose-local.yml down
```

---

## 檢查：這一章做完的狀態

- [ ] Prometheus 的 **Target health** 六個 job 都是 UP
- [ ] `container_memory_working_set_bytes{name="mysql"}` 查得到資料
- [ ] 自己建的 Dashboard 有四個 panel，送出任務後圖上看得到變化
- [ ] 停掉 `crawler_twse` 後，告警依序經過 Pending、Firing，啟動後回到 Normal
- [ ] 說得出為什麼 `flower_events_total` 要套 `rate()`，而 `messages_ready` 不用
- [ ] 說得出 `up` 是 0 與「查不到資料」各代表什麼

## 想一想

**Q1：佇列的 Ready 是 0，「每分鐘完成任務數」也是 0。系統正常嗎？**

單看這兩個數字無法判斷。沒有人送任務時是這個樣子；producer 或排程停了，也是這個樣子。要多看一個「應該有任務卻沒有」的訊號，例如 Airflow DAG 的執行紀錄，或 MySQL 裡最新一筆股價的日期。監控只能回答你有放進去的問題。

**Q2：`flower_worker_online` 這個指標會記錄 worker 是否在線。為什麼告警建議用 RabbitMQ 的 worker 數？**

Flower 是收到 worker 送出的「離線」事件後，才把數字改成 0。worker 被強制終止時來不及送出事件，數字可能停在 1。RabbitMQ 的數字來自連線本身，連線斷了就會減少。選指標時要先問：**它是誰量的，那個東西壞掉時，這個數字還準嗎？**

**Q3：任務在 Flower 顯示 SUCCESS，但資料沒有進 MySQL（第 7 章 Q2）。本章的 Dashboard 看得出來嗎？**

看不出來。本章監控的是「系統有沒有在運作」，不是「資料對不對」。資料的檢查要另外做，例如每天查詢當日筆數，低於平常就告警。這一類稱為**資料品質監控**，可以寫成 Airflow DAG 的最後一個 task。

**Q4：為什麼不把 `stock_id` 放進標籤，這樣每支股票的狀況都看得到？**

每一種標籤組合都是一條獨立的時間序列。上千支股票，乘上事件類型與 worker 數，會變成數萬條，每 15 秒寫入一次。單支股票的狀況用 Flower、log 或直接查 MySQL。

## 練習

1. **磁碟告警**：用 Part C 的磁碟查詢建一條告警。先把門檻設成低於目前的使用率，確認它會觸發，再改回 85%
2. **看見失敗**：照第 4 章啟動 `crawler.worker_demo` 並執行 `producer_demo_fail.py`，在完成版 Dashboard 的「最近 15 分鐘失敗與重試」觀察。第 4 章的 `REQUEUE_TEST` 會一直重複執行，看完記得停掉 worker 並清空佇列
3. **增加 worker 的效果**：在本機多開一個聽 `twse` 的 worker，送 60 個任務，比較一個與兩個 worker 時「每分鐘完成任務數」的差別
4. **匯出成檔案**：把 `我的爬蟲監控` 匯出成 JSON，放進 `monitoring/grafana/dashboards/`，重啟 Grafana，確認它出現在「完成版」資料夾
5. **（接補充M）**：補充M 用 Terraform 建了 VM。寫出要讓全組都能看到 Grafana，防火牆規則需要改哪些參數，只跑 `terraform plan` 核對

## 排錯

| 症狀 | 原因 | 處理 |
|------|------|------|
| rabbitmq、flower 是 DOWN，錯誤是 `no such host` | 爬蟲系統沒有啟動，或兩個 compose 檔在不同資料夾執行，所以不在同一個網路 | 在 repo 根目錄執行 `docker compose ls`，應該只有一個專案；分成兩個就都停掉，回到根目錄重起 |
| 查 `container_` 沒有資料，或結果都沒有 `name` 標籤 | cAdvisor 沒有連上 Docker | `docker logs cadvisor 2>&1 \| grep -i factory` 看原因。Docker 29 起的新安裝要能讀到 containerd 的 socket，確認 `/var/run` 有掛進去、版本是 0.62.0 以上；仍然不行，容器的資源先用 `docker stats` 看 |
| 查 `flower_` 沒有資料 | Flower 啟動之後還沒有任何任務 | 送一批任務，等 15 秒再查 |
| `rate()` 的圖是空的 | 時間範圍太短，或資料才收了不到兩次 | 改用 `[2m]`，等一分鐘 |
| 第一次失敗沒有算進 `increase()` | 這條時間序列第一次出現時值就是 1，沒有「之前」可以比較 | 正常。第二次起會計入 |
| Grafana 的 panel 顯示 No data | 查詢寫錯，或時間範圍內沒有資料 | 把同一句查詢貼到 Prometheus 執行。那邊有資料，問題就在 Grafana 的時間範圍或資料來源 |
| Grafana 的頁面一直停在 Loading | Docker 的記憶體不足 | 用 `docker stats` 看各容器用量，調高 Docker 的記憶體；或先 `docker stop cadvisor`，只是少了容器層的圖 |
| Grafana 連不上 Prometheus | `url` 寫成 `localhost:9090` | 改成 `http://prometheus:9090` |
| 改了 `prometheus.yml` 沒有生效 | Prometheus 不會自動重讀設定檔 | `docker compose -f docker-compose-monitoring.yml restart prometheus` |
| Prometheus 一直重啟 | 設定檔格式錯誤，通常是縮排 | `docker logs prometheus` 會指出行數 |
| port 3001 或 9090 被占用 | 其他程式正在使用 | 改 compose 裡冒號左邊的數字 |
| 忘記 Grafana 密碼 | 密碼存在 volume 裡，改環境變數不會生效 | `docker exec grafana grafana cli admin reset-admin-password 新密碼` |

## 本章總結

- Prometheus 定時去各個 target 拿數字並存下來；Grafana 負責查詢、畫圖與告警
- 拿不到數字本身就是訊號，看 `up`
- gauge 直接看，counter 套 `rate()`，histogram 用 `histogram_quantile()`；先 `rate` 再 `sum`
- RabbitMQ 與 Flower 內建 Prometheus 格式；主機用 node-exporter，容器用 cAdvisor
- 資料來源與 Dashboard 寫成檔案進 git，環境重建時會自動載入
- 告警要有持續時間，而且只發「收到之後要動手處理」的那幾種

## 延伸閱讀

- [Prometheus 官方文件：Overview](https://prometheus.io/docs/introduction/overview/)
- [PromQL 基本語法](https://prometheus.io/docs/prometheus/latest/querying/basics/)
- [RabbitMQ：用 Prometheus 與 Grafana 監控](https://www.rabbitmq.com/docs/prometheus)
- [Flower：Prometheus Integration](https://flower.readthedocs.io/en/latest/prometheus-integration.html)
- [Grafana Alerting 文件](https://grafana.com/docs/grafana/latest/alerting/)

---

第 7 章的排錯 SOP 仍然適用，差別在起點：以前是有人發現資料沒進來，才開始查；現在是告警先指出哪一層有問題，再打開對應的介面往下找。
