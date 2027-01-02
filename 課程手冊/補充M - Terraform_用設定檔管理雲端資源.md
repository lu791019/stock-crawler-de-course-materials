# 補充M - Terraform：用設定檔管理雲端資源

> 本章是選讀章節。前置：第 14 章（GCP 專案、gcloud、VM 與防火牆）、第 15 章（BigQuery 資料集）。
>
> 第 14 章起，雲端資源都是一條一條 `gcloud` 指令建出來的。指令能重跑，但它不記得建過什麼：同一條 `create` 跑第二次會報「已存在」，想改設定要換另一條指令，想全部收掉要自己列清單。本章改用 Terraform：**把「要有哪些資源」寫成設定檔，由 Terraform 比對現況，決定要新增、修改還是刪除**。

## 本章用到的工具與服務

| 工具／服務 | 類型 | 在本章做什麼 |
|-----------|------|-------------|
| Terraform | 指令列工具 | 讀設定檔、比對現況、呼叫 GCP API 建立與刪除資源 |
| Google Provider | Terraform 外掛 | 把設定檔裡的 GCP 資源翻成 API 呼叫 |
| gcloud／bq CLI | 既有工具 | 提供登入憑證；驗證 Terraform 建出來的資源 |
| BigQuery | GCP 服務 | 第一個練習資源：空的資料集 |
| Compute Engine | GCP 服務 | 第二組練習資源：一台 VM 與一條防火牆規則 |

## 做完這一章你會

1. 說得出「指令式」（gcloud）與「宣告式」（Terraform）的差別
2. 寫出 `provider`、`resource`、`variable`、`output` 四種區塊
3. 跑完 `init → validate → plan → apply → destroy`，並在按下 yes 之前讀懂 plan
4. 說得出 state（狀態檔）記了什麼、為什麼不能進 git
5. 把第 14 章建 VM 的 `gcloud` 指令逐項對應到 Terraform 設定
6. 用 `for_each` 一次建多個同類資源，用 `prevent_destroy` 擋下誤刪

## 先搞懂

### Terraform 是什麼

Terraform 是 HashiCorp（現在屬於 IBM）在 2014 年推出的工具，用文字設定檔描述需要哪些雲端資源，再由它呼叫雲端平台的 API 建立、修改、刪除。它是一支在你電腦上執行的指令列程式，不需要另外架伺服器。

它要解決的是這幾個問題：

| 用 Console 或指令建環境 | 改用 Terraform |
|----------------------|---------------|
| 環境怎麼建的，只有當時操作的人知道 | 設定檔就是紀錄，打開就看得到 |
| 測試環境與正式環境慢慢變得不一樣 | 同一份設定檔，換變數就建出另一套 |
| 誰改了防火牆、為什麼改，查不到 | 每次改動都是一筆 git commit |
| 專題結束，忘記刪掉的資源繼續計費 | 一條指令刪除它建立的全部資源 |

**由四個部分組成**：

| 部分 | 作用 | 本章在哪裡用到 |
|------|------|--------------|
| CLI（`terraform` 指令） | 讀設定、算差異、執行 | 全章 |
| HCL（HashiCorp Configuration Language） | 寫設定檔的語言，檔名結尾是 `.tf` | Part B 起 |
| Provider | 連接各平台的外掛，GCP、AWS、Azure、GitHub、Cloudflare 都有 | B-1、B-2 |
| State | 記錄哪些資源歸它管 | Part F |

[Terraform Registry](https://registry.terraform.io/) 是公開的外掛與文件網站，provider 從這裡下載，每種資源的參數也在這裡查。

**它不負責什麼**：Terraform 管的是「有哪些機器與服務」。機器裡要裝什麼軟體、容器怎麼跑、資料怎麼流，由別的工具負責：

| 層次 | 工具 | 課程章節 |
|------|------|---------|
| 雲端資源：VM、網路、資料庫、權限 | **Terraform** | 本章 |
| 機器裡的軟體與設定 | Ansible、開機腳本 | 第 14 章用手動安裝 |
| 容器的組合 | Docker Compose、Kubernetes | 第 13 章 |
| 資料流程的排程 | Airflow | 第 10～12 章 |

**同類工具怎麼選**：

| 工具 | 特點 | 適合 |
|------|------|------|
| **Terraform** | 支援的平台最廣，文件與範例多 | 多數情況，也是職缺中常見的要求 |
| **OpenTofu** | 從 Terraform 分出來的開源版本，語法幾乎相同 | 需要完全開源授權的團隊 |
| **Pulumi** | 用 Python、TypeScript 等程式語言撰寫 | 不想另外學 HCL 的開發團隊 |
| **CloudFormation** | AWS 官方服務，只支援 AWS | 只使用 AWS 的團隊 |

> 授權：Terraform 從 1.6 版（2023 年）起改用 BSL 授權，自己或公司內部使用不受影響，限制的是拿它做成競爭產品。OpenTofu 是因為這次改動而出現的，由 Linux Foundation 管理。

**什麼時候值得用**：環境要重建、要有兩套以上、或多人一起維護時，效益明顯。只開一台 VM 練習幾天，用 `gcloud` 就夠了。

### 指令式 vs 宣告式

同樣是「要一台 VM」，兩種寫法描述的東西不同：

| | gcloud 指令（第 14 章） | Terraform 設定檔（本章） |
|---|---|---|
| 你寫的是 | 要執行的**動作**：建立、修改、刪除 | 想要的**結果**：有一台這樣的 VM |
| 跑第二次 | 報錯：資源已存在 | 比對後沒有差異，什麼都不做 |
| 改設定 | 查出對應的 `update` 指令 | 改設定檔裡的值，再跑同一條指令 |
| 全部收掉 | 自己列清單逐一 `delete` | 一條 `terraform destroy` |
| 動手前看得到會發生什麼 | 看不到 | `terraform plan` 先列出來 |

用設定檔管理基礎設施，這個做法叫 **Infrastructure as Code（IaC，基礎設施即程式碼）**。設定檔是純文字，所以能進 git、能開 PR 讓別人看過再套用。

第 6 章的 upsert 是同一個觀念：跑幾次，結果都一樣（冪等）。upsert 用在資料，Terraform 用在雲端資源。

### Terraform 的三個角色

```
 設定檔（*.tf）          state（terraform.tfstate）        GCP 上的實際資源
 你想要的樣子            Terraform 記得自己建過什麼          現在真正的樣子
      │                          │                              │
      └──────────────┬───────────┴──────────────────────────────┘
                     ▼
              terraform plan：比對三者，列出要新增／修改／刪除的項目
                     ▼
              terraform apply：你確認之後，透過 Google Provider 呼叫 GCP API
```

- **Provider** 是外掛，每個雲端平台一個。本章用 `google`；換成 AWS 就用 `aws`，區塊的寫法相同，資源名稱與參數不同
- **state** 是一份 JSON，記錄「設定檔裡的哪個區塊」對應「雲端上的哪個資源」。少了它，Terraform 不知道哪些資源歸它管

### 設定檔的語法只有一種形狀

```hcl
區塊類型 "標籤一" "標籤二" {
  參數 = 值
}
```

以本章第一個資源為例：

```hcl
resource "google_bigquery_dataset" "lab" {
  dataset_id = "tf_lab"
}
```

| 位置 | 值 | 意思 |
|------|----|------|
| 區塊類型 | `resource` | 要建立一個資源 |
| 標籤一 | `google_bigquery_dataset` | 資源種類，由 provider 定義 |
| 標籤二 | `lab` | 在設定檔裡的代號，自己取，只給 Terraform 用 |
| 參數 | `dataset_id` | 雲端上真正的名稱 |

代號與雲端名稱是兩回事：Console 上看到的是 `tf_lab`，設定檔裡引用它寫 `google_bigquery_dataset.lab`。

區塊裡可以再放區塊，叫做**巢狀區塊**，用來把同一組參數收在一起。Part E 的 VM 會用到，開機磁碟的設定就是兩層：

```hcl
  boot_disk {
    initialize_params {
      size = 20
    }
  }
```

分辨方式是看有沒有等號：`size = 20` 是參數，`boot_disk { ... }` 是區塊，名稱與大括號之間不加 `=`。哪些名稱是參數、哪些是區塊，由 provider 定義，文件頁面會標示。

## 一步一步

> 本章的資源全部以 `tf_lab`／`tf-lab` 開頭，不會動到前面章節的 VM 與資料集。完成版在 repo 的 `gcp/terraform/`，卡住時可以對照。

### Part A：安裝與登入

**A-1 安裝**

macOS：

```bash
brew tap hashicorp/tap
brew install hashicorp/tap/terraform
```

Ubuntu／WSL：

```bash
wget -O - https://apt.releases.hashicorp.com/gpg | sudo gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(lsb_release -cs) main" | sudo tee /etc/apt/sources.list.d/hashicorp.list
sudo apt update && sudo apt install terraform
```

驗證：

```bash
terraform version    # 1.5 以上即可
```

**A-2 讓 Terraform 取得你的身分**

```bash
gcloud auth application-default login
```

瀏覽器會開啟授權頁，選你的課程帳號。這條指令跟第 14 章的 `gcloud auth login` 是兩份憑證：

| 指令 | 憑證給誰用 |
|------|-----------|
| `gcloud auth login` | `gcloud`、`bq` 指令本身 |
| `gcloud auth application-default login` | 在你電腦上跑的程式，Terraform 屬於這一類 |

> 終端機裡如果還留著第 15 章的 `GOOGLE_APPLICATION_CREDENTIALS`，Terraform 會優先使用那把金鑰，而那個服務帳戶沒有建 VM 的權限。先執行 `unset GOOGLE_APPLICATION_CREDENTIALS`。

### Part B：第一個資源——空的 BigQuery 資料集

空的資料集不收費，建立與刪除都很快，適合拿來走第一次完整流程。

**B-1 建資料夾與兩個檔案**

```bash
mkdir -p ~/tf-lab && cd ~/tf-lab
```

`versions.tf`：

```hcl
terraform {
  required_version = ">= 1.5"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.0"
    }
  }
}

provider "google" {
  project = "你的專案ID"
  region  = "asia-east1"
  zone    = "asia-east1-b"
}
```

`main.tf`：

```hcl
resource "google_bigquery_dataset" "lab" {
  dataset_id  = "tf_lab"
  location    = "asia-east1"
  description = "Terraform 練習用"
}
```

- `version = "~> 8.0"` 表示接受 8.x 的更新、不接受 9.0。大版本可能改掉參數寫法，所以要鎖住
- 檔名可以自己取。Terraform 會讀資料夾裡所有 `.tf` 檔、當成同一份設定，檔案順序不影響結果

**B-2 init：下載外掛**

```bash
terraform init
```

看到 `Terraform has been successfully initialized!` 就完成。資料夾裡多了兩樣東西：

| 項目 | 是什麼 | 進 git |
|------|--------|--------|
| `.terraform/` | 下載回來的 provider 程式 | 不進 |
| `.terraform.lock.hcl` | 實際使用的 provider 版本 | 要進，作用跟 `uv.lock` 相同 |

**B-3 fmt 與 validate：先檢查寫法**

```bash
terraform fmt         # 自動排版，印出有改動的檔名
terraform validate    # Success! The configuration is valid.
```

| 指令 | 檢查什麼 | 會連線到 GCP 嗎 |
|------|---------|----------------|
| `fmt` | 縮排與對齊 | 不會 |
| `validate` | 語法、參數名稱、型別 | 不會 |
| `plan` | 設定檔與現況的差異 | 會 |

少了大括號、參數名稱打錯，`validate` 幾秒內就會指出檔名與行數。參數**值**是否有效（例如不存在的機型）它看不出來，有些要到 `apply` 時由 GCP 回報。

**B-4 plan：先看會發生什麼**

```bash
terraform plan
```

輸出的重點是開頭的符號與最後一行：

```
  # google_bigquery_dataset.lab will be created
  + resource "google_bigquery_dataset" "lab" {
      + dataset_id  = "tf_lab"
      + description = "Terraform 練習用"
      + location    = "asia-east1"
      ...
    }

Plan: 1 to add, 0 to change, 0 to destroy.
```

`plan` 只讀取、不修改。每次 `apply` 之前都先讀這段輸出：

| 符號 | 意思 |
|------|------|
| `+` | 新增 |
| `~` | 直接修改，資源還在 |
| `-` | 刪除 |
| `-/+` | **先刪除再重建**，資源裡的內容會消失 |

**B-5 apply：套用**

```bash
terraform apply
```

它會再列一次 plan，輸入 `yes` 才執行。看到 `Apply complete! Resources: 1 added, 0 changed, 0 destroyed.` 之後驗證：

```bash
bq ls                  # 清單裡有 tf_lab
terraform state list   # google_bigquery_dataset.lab
```

**B-6 再跑一次 apply**

```bash
terraform apply
# No changes. Your infrastructure matches the configuration.
```

設定檔與現況一致，所以沒有事情要做。這就是宣告式與指令式的差別。

> **專案沒有啟用帳單時，這一步會得到 403 `billingNotEnabled`。** BigQuery 會替這類專案的資料集加上 60 天的資料表到期時間，設定檔裡沒有寫，Terraform 就會嘗試移除它，而 BigQuery 不允許。處理方式有兩種：到 Console 的「帳單」頁面連結帳單帳戶（Part E 的 VM 也需要）；或在每個 `google_bigquery_dataset` 區塊補上這兩行，把現況寫進設定檔：
>
> ```hcl
>   default_table_expiration_ms     = 5184000000 # 60 天
>   default_partition_expiration_ms = 5184000000
> ```

### Part C：修改，以及有人繞過 Terraform 改了設定

**C-1 改設定檔**

把 `main.tf` 的 `description` 改成 `"Terraform 練習用 v2"`，執行 `terraform plan`：

```
  ~ resource "google_bigquery_dataset" "lab" {
      ~ description = "Terraform 練習用" -> "Terraform 練習用 v2"
        ...
    }

Plan: 0 to add, 1 to change, 0 to destroy.
```

符號是 `~`，直接修改。執行 `terraform apply` 套用。

**C-2 看一次「先刪除再重建」（只跑 plan，不套用）**

把 `location` 改成 `"US"`，執行 `terraform plan`：

```
-/+ resource "google_bigquery_dataset" "lab" {
      ~ location = "asia-east1" -> "US" # forces replacement
```

資料集的位置建立後不能更改，Terraform 能做的只有刪掉重建。輸出裡的 `forces replacement` 會標明是哪個參數造成的。**看到它就停下來**，確認裡面沒有資料再決定。

把 `location` 改回 `"asia-east1"`，再跑一次 `plan`，確認回到 `No changes`。

**C-3 設定飄移（drift）**

用 `bq` 指令改掉說明，模擬有人直接在 Console 上修改：

```bash
bq update --description "從 Console 改的" 你的專案ID:tf_lab
terraform plan
```

plan 會列出一項修改：把說明改回設定檔裡的值。現況與設定檔不一致，叫做**設定飄移**。

處理方式有兩種：設定檔是對的，就 `apply` 蓋回去；手動改的才是對的，就把新值寫進設定檔。這裡執行 `terraform apply` 蓋回去。

### Part D：把會變的值抽成變數

專案 ID 直接寫在 `versions.tf` 裡，換一個人用就要改程式。跟補充G 的 `.env` 一樣，把會變的值移出去。

`variables.tf` 宣告有哪些變數：

```hcl
variable "project_id" {
  description = "你的 GCP 專案 ID"
  type        = string
}
```

`terraform.tfvars` 填值，不進 git：

```hcl
project_id = "你的專案ID"
```

`versions.tf` 改成引用變數：

```hcl
provider "google" {
  project = var.project_id
  region  = "asia-east1"
  zone    = "asia-east1-b"
}
```

執行 `terraform plan`，結果是 `No changes`：寫法變了，要的資源沒變。

`terraform.tfvars` 這個檔名會自動載入。其他檔名要自己指定，例如 `terraform plan -var-file="dev.tfvars"`。

> 用 `dev.tfvars` 與 `prod.tfvars` 分環境時，兩邊要有**各自的 state**。在同一個資料夾先套用 dev、再套用 prod，Terraform 會認為你要把 dev 的資源改成 prod 的樣子。常見做法是一個環境一個資料夾，或使用 `terraform workspace`。

### Part E：VM 與防火牆——對照第 14 章

第 14 章的 Part F 與 Part I 用三條指令完成：建 VM、建防火牆規則、幫 VM 掛標籤。寫成 Terraform 是兩個區塊。

`variables.tf` 加兩個變數：

```hcl
variable "my_ip" {
  description = "允許連進 VM 的來源，格式是 你的IP/32"
  type        = string
}

variable "machine_type" {
  description = "練習 VM 的機型"
  type        = string
  default     = "e2-small"
}
```

`machine_type` 比 `my_ip` 多了一行 `default`，差別在要不要填值：

| 變數 | 有沒有 `default` | `terraform.tfvars` 沒寫時 |
|------|-----------------|--------------------------|
| `my_ip` | 沒有 | 必填，執行時會停下來要求輸入 |
| `machine_type` | 有 | 使用預設值 `e2-small` |

每個人都不同的值不設預設值，多數人用同一個的才設。要換機型時，在 `terraform.tfvars` 加一行 `machine_type = "e2-medium"` 就會蓋過預設值。

`terraform.tfvars` 加一行，IP 用 `curl -4 ifconfig.me` 查：

```hcl
my_ip = "你的IP/32"
```

`main.tf` 接在資料集後面：

```hcl
resource "google_compute_firewall" "lab_web" {
  name          = "tf-lab-web"
  network       = "default"
  source_ranges = [var.my_ip]
  target_tags   = ["tf-lab"]

  allow {
    protocol = "tcp"
    ports    = ["8080"]
  }
}

resource "google_compute_instance" "lab" {
  name         = "tf-lab-vm"
  machine_type = var.machine_type
  tags         = google_compute_firewall.lab_web.target_tags

  boot_disk {
    initialize_params {
      image = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
      size  = 20
    }
  }

  network_interface {
    network = "default"
    access_config {} # 有這個區塊才會配外部 IP
  }

  service_account {
    scopes = ["cloud-platform"]
  }
}
```

逐項對照：

| 第 14 章的 gcloud 參數 | Terraform 的寫法 |
|----------------------|-----------------|
| `instances create stock-crawler-vm` | `name` |
| `--zone=asia-east1-b` | `provider` 區塊的 `zone`（預設值） |
| `--machine-type` | `machine_type` |
| `--image-project`＋`--image-family` | `image = "專案/family"` |
| `--boot-disk-size=20GB` | `size = 20` |
| `--scopes=cloud-platform` | `service_account` 區塊的 `scopes` |
| 不用寫，預設就有外部 IP | 要寫 `access_config {}` |
| `firewall-rules create --allow --source-ranges --target-tags` | `google_compute_firewall` 的三個對應參數 |
| `instances add-tags` | `tags` |

VM 的 `tags` 沒有再寫一次 `"tf-lab"`，而是引用防火牆規則的值。這樣做有兩個效果：標籤只需要在一個地方改；Terraform 看得出 VM 依賴防火牆規則，會先建規則、再建 VM。**建立順序由引用關係決定，不由檔案裡的先後決定。**

`outputs.tf` 讓 Terraform 印出外部 IP：

```hcl
output "vm_external_ip" {
  description = "練習 VM 的外部 IP"
  value       = google_compute_instance.lab.network_interface[0].access_config[0].nat_ip
}
```

套用並驗證：

```bash
terraform plan     # Plan: 2 to add, 0 to change, 0 to destroy.
terraform apply
terraform output vm_external_ip
gcloud compute instances list
```

`instances list` 看得到 `tf-lab-vm`，外部 IP 與 `terraform output` 相同。

### Part F：看一眼 state

```bash
terraform state list
# google_bigquery_dataset.lab
# google_compute_firewall.lab_web
# google_compute_instance.lab

terraform state show google_compute_instance.lab
```

`state show` 列出這台 VM 的全部屬性，內容來自資料夾裡的 `terraform.tfstate`。三條規則：

- **不進 git**：state 以明文存放資源屬性。用 Terraform 建資料庫時，密碼也會寫在裡面
- **不手動編輯、不刪除**：刪掉 state 不會刪掉雲端資源，只會讓 Terraform 忘記它們。下次 `apply` 會嘗試重建，然後得到「已存在」的錯誤
- **團隊要共用同一份**：放在個人電腦上，別人就不知道資源已經建過。作法見〈團隊怎麼用〉

`.gitignore` 要有這幾行（課程 repo 已加上）：

```
.terraform/
*.tfstate
*.tfstate.*
*.tfvars
```

### Part G：一次建多個，以及防止誤刪

**G-1 `for_each`：同類資源不要複製貼上**

第 15 章的倉儲有 raw、stage、app 三層，每層一個資料集。逐一寫就是三個幾乎相同的區塊，要改位置得改三次。用 `for_each` 只寫一次，`main.tf` 接在最後面：

```hcl
resource "google_bigquery_dataset" "layer" {
  for_each = toset(["stage", "app"])

  dataset_id = "tf_lab_${each.key}"
  location   = "asia-east1"
}
```

- `toset([...])` 把清單轉成集合，清單裡有幾項就建幾個
- `each.key` 是目前這一項的值，`${...}` 把它放進字串，得到 `tf_lab_stage` 與 `tf_lab_app`

```bash
terraform plan     # Plan: 2 to add, 0 to change, 0 to destroy.
terraform apply
terraform state list
# google_bigquery_dataset.lab
# google_bigquery_dataset.layer["app"]
# google_bigquery_dataset.layer["stage"]
# google_compute_firewall.lab_web
# google_compute_instance.lab
```

state 用名稱記住每一個，所以從清單拿掉 `"app"`，plan 只會刪除 `tf_lab_app`，另一個不受影響。

**G-2 `prevent_destroy`：重要的資源不准刪**

在 `google_bigquery_dataset.lab` 的區塊裡加上 `lifecycle`：

```hcl
resource "google_bigquery_dataset" "lab" {
  dataset_id  = "tf_lab"
  location    = "asia-east1"
  description = "Terraform 練習用"

  lifecycle {
    prevent_destroy = true
  }
}
```

執行 `terraform plan -destroy`，它只列出刪除計畫、不會執行。這次會得到錯誤：

```
Error: Instance cannot be destroyed
```

把 `location` 改掉造成的「先刪除再重建」也會被擋下。正式環境的資料庫、存放原始資料的資料集適合加上這個設定。

它的限制是：**保護寫在區塊裡，整個區塊刪掉，保護也跟著消失**，下一次 `apply` 就會刪除資源。所以設定檔的改動仍然要看過 plan。

看完把 `lifecycle` 區塊拿掉，否則收工的 `destroy` 會失敗。

## 收工：全部刪除

```bash
terraform destroy
```

它會列出要刪除的項目。**確認清單只有五個 `tf_lab`／`tf-lab` 開頭的資源**，再輸入 `yes`。最後一行是 `Destroy complete! Resources: 5 destroyed.`

```bash
gcloud compute instances list    # 沒有 tf-lab-vm
bq ls                            # 沒有 tf_lab 開頭的資料集
```

`destroy` 只會刪除 state 裡記錄的資源，第 14 章用 `gcloud` 建的 `stock-crawler-vm` 不在其中，不受影響。

設定檔還留著，下次 `terraform apply` 就能建出同樣的一組。跟第 14 章的 `stop` 不同，`destroy` 連磁碟一起刪除，VM 裡的檔案不會保留。

## 補充：課程用過的其他服務，對應到哪個資源

第 14～17 章與補充H 建過的東西，都有對應的 Terraform 資源。寫法跟本章相同：到 [Google Provider 文件](https://registry.terraform.io/providers/hashicorp/google/latest/docs)搜尋資源名稱，從頁面上的 Example Usage 開始改。

| 課程裡建過的 | Terraform 資源 | 注意 |
|-------------|---------------|------|
| 服務帳戶（第 14 章） | `google_service_account` | 只建立帳戶，不包含權限 |
| 專案權限（第 14 章） | `google_project_iam_member` | 用 `_member`，一次加一筆。`_policy` 會覆蓋整個專案的權限，可能把自己也移除 |
| BigQuery 資料表（第 15 章） | `google_bigquery_table` | 可以管表的結構，不管裡面的資料 |
| Cloud SQL（第 16 章） | `google_sql_database_instance` | 建立要數分鐘，會計費。預設開啟刪除保護 |
| Secret Manager（第 16 章） | `google_secret_manager_secret` | 只用它建「容器」。密碼內容另外用 `gcloud` 存，才不會進 state |
| Cloud Run（補充H） | `google_cloud_run_v2_service` | image 要先推上倉庫 |

文件頁面固定分三段：**Example Usage** 是可以直接改的範例，**Argument Reference** 是你可以設定的參數（標示 Required 的必填），**Attributes Reference** 是建立後才知道的值，例如外部 IP。

## 補充：已經用 gcloud 建好的資源，怎麼交給 Terraform

前面章節的資源不必刪掉重建，`import` 區塊可以把現有資源登記進 state。以第 15 章的 `raw` 資料集為例，**以下只跑 plan、不套用**。

新增 `import.tf`：

```hcl
import {
  to = google_bigquery_dataset.raw
  id = "projects/你的專案ID/datasets/raw"
}

resource "google_bigquery_dataset" "raw" {
  dataset_id = "raw"
  location   = "asia-east1"
}
```

```bash
terraform plan
# Plan: 1 to import, 0 to add, 0 to change, 0 to destroy.
```

- `1 to import` 而且其他都是 0，代表設定檔描述的跟現況一致
- 出現 `to change` 或 `to destroy`，代表設定檔漏寫或寫錯，要先補到一致再套用

看完把 `import.tf` 刪掉。一旦真的匯入，`raw` 就歸這個資料夾管，之後在這裡跑 `terraform destroy` 會把它列進刪除清單。

## 補充：團隊怎麼用

一個人練習時，state 放在自己的電腦上就夠。團隊共用要多做兩件事。

**① state 放到 Cloud Storage**：先建一個 bucket，再到 `versions.tf` 的 `terraform` 區塊裡加：

```hcl
  backend "gcs" {
    bucket = "你的bucket名稱"
    prefix = "stock-crawler"
  }
```

重新執行 `terraform init`，它會詢問要不要把本機的 state 搬上去。之後所有人讀寫同一份，而且有人正在 `apply` 時，其他人會被鎖住，不會同時修改。

**② 改動走 PR**：設定檔的改動開 PR，把 `plan` 的輸出貼上去給組員看，合併後才 `apply`。這跟補充I 的流程相同，差別是 CI 檢查的對象從程式變成基礎設施。

## 檢查：這一章做完的狀態

- [ ] 連續跑兩次 `terraform apply`，第二次顯示 `No changes`
- [ ] 說得出 `~` 與 `-/+` 的差別，以及看到 `forces replacement` 該怎麼做
- [ ] `terraform output vm_external_ip` 的值與 `gcloud compute instances list` 一致
- [ ] `for_each` 的清單拿掉一項，plan 只刪除那一項
- [ ] 說得出 `terraform.tfstate` 為什麼不進 git，`.terraform.lock.hcl` 為什麼要進
- [ ] `terraform destroy` 之後，VM 與資料集清單裡都沒有 `tf-lab`／`tf_lab`

## 想一想

**Q1：repo 裡的 `gcp/create-vm.sh` 也能重跑、也能進 git。它跟本章的設定檔差在哪？**

腳本記錄的是動作。連續執行兩次，第二次會因為 VM 已存在而報錯；把機型改掉再執行，得到的還是「已存在」，不會去修改原本那台。設定檔記錄的是結果：第二次執行顯示 `No changes`，改了機型就列出差異。另外，腳本不知道怎麼收掉它建立的東西，Terraform 有 state，一條 `destroy` 就能完成。

**Q2：組員在 Console 上幫 `tf-lab-web` 多開了一個 port，沒有告訴任何人。下一次有人跑 `terraform apply` 會發生什麼？**

plan 會列出一項修改，把 port 改回設定檔的內容；沒有細看就輸入 `yes`，組員開的 port 會被關掉。這就是 C-3 的設定飄移。團隊要先約定：Terraform 管的資源只從設定檔改，Console 只用來看。緊急狀況在 Console 改了，事後要補進設定檔。

**Q3：爬蟲每天寫進 `raw` 的資料，適合用 Terraform 管理嗎？**

不適合。Terraform 管的是「有這個資料集、有這張表」，屬於很少變動的結構。每天增加的資料列由爬蟲與 Airflow 負責。判斷方式是看變動的頻率與來源：人決定、偶爾改的，放設定檔；程式產生、每天變的，不放。

## 練習

練習 1、2 要先 `terraform apply` 把資源建回來。

1. 把 `machine_type` 改成 `e2-medium`，只跑 `plan`，看它是 `~` 還是 `-/+`。實際套用會遇到什麼限制？查文件中的 `allow_stopping_for_update`
2. 在 `for_each` 的清單加上 `"mart"`，套用後用 `bq ls` 驗證；再從清單拿掉它，確認 plan 只刪除這一個
3. 把 Part E 的設定改成能完整取代 `gcp/create-vm.sh`（名稱、機型、標籤都對上），只跑 `plan` 核對輸出

做完再執行一次 `terraform destroy`。

## 排錯

| 症狀 | 原因 | 處理 |
|------|------|------|
| macOS 安裝時出現 `Your Command Line Tools are below the minimum supported version` | Xcode Command Line Tools 版本太舊，Homebrew 不繼續安裝 | 「系統設定 → 一般 → 軟體更新」更新 Command Line Tools，再執行一次 `brew install` |
| `could not find default credentials` | 沒做 A-2 的登入 | `gcloud auth application-default login` |
| `apply` 時 403，提示沒有 `bigquery.datasets.create` 權限 | A-2 在瀏覽器選到別的 Google 帳號；`plan` 不檢查建立權限，所以到 `apply` 才失敗 | 重跑 `gcloud auth application-default login`，選課程專案的帳號 |
| 403，提示缺少 `compute.` 開頭的權限 | `GOOGLE_APPLICATION_CREDENTIALS` 指向第 15 章的服務帳戶金鑰 | `unset GOOGLE_APPLICATION_CREDENTIALS` 後重跑 |
| 403，提示 API 沒有啟用 | 這個專案沒啟用 Compute Engine API | `gcloud services enable compute.googleapis.com`，等一分鐘再跑 |
| 建 VM 或防火牆時提示 `requires billing to be enabled` | 專案沒有連結帳單帳戶，或帳單已停用 | Console 的「帳單」頁面連結帳單帳戶，等幾分鐘再跑 |
| 修改資料集時 403 `billingNotEnabled`，提示 `default table expiration time must be less than 60 days` | 專案沒有啟用帳單，BigQuery 自動加上的到期時間與設定檔不一致 | 連結帳單帳戶，或照 B-6 補上兩行到期時間 |
| 409 `Already Exists` | 雲端上已有同名資源，但 state 沒有記錄 | 換名稱，或照〈補充〉用 `import` 登記 |
| `Instance cannot be destroyed` | 資源設了 `prevent_destroy` | 確定要刪，先拿掉 `lifecycle` 區塊再執行 |
| 執行後要求輸入 `var.project_id` | 沒有 `terraform.tfvars`，或檔名不同 | 補上檔案；其他檔名要加 `-var-file` |
| `Error acquiring the state lock` | 另一個 `terraform` 還在執行 | 等它跑完；確認沒有人在用，才考慮 `terraform force-unlock` |
| 瀏覽器連不上 `http://{VM外部IP}:8080` | VM 上沒有服務在聽 8080，本章只開了防火牆 | 正常。要看到畫面，照第 14 章 Part G 起 nginx |
| `destroy` 資料集失敗，提示仍在使用中 | 資料集裡有表 | 確認資料可以刪除後先刪表。這是預設的保護 |

## 本章總結

- gcloud 描述動作，Terraform 描述結果；同一份設定檔套用幾次，結果都相同
- 固定流程是 `init → validate → plan → apply`，按下 yes 之前先看有沒有 `-` 與 `-/+`
- state 記錄哪些資源歸 Terraform 管，不進 git、不手動改；團隊共用時放 Cloud Storage
- 同類資源用 `for_each`；不能誤刪的資源加 `prevent_destroy`
- 資源之間用引用連起來，建立順序由引用關係決定
- 用 `gcloud` 建的資源不受影響；要納入管理，用 `import` 而不是重建

## 延伸閱讀

- [Terraform 官方教學：Google Cloud 入門](https://developer.hashicorp.com/terraform/tutorials/gcp-get-started)
- [Terraform 官方教學：設定檔語法](https://developer.hashicorp.com/terraform/tutorials/configuration-language)：變數、輸出、函式與條件式的寫法
- [Google Provider 文件](https://registry.terraform.io/providers/hashicorp/google/latest/docs)：查每種資源的參數
- [iT 邦幫忙 Day23：Terraform 基礎介紹](https://ithelp.ithome.com.tw/articles/10394591)（boicelu）：用 AWS VPC 說明同一套觀念，同系列 Day24 起談專案架構

---

第 14 章的 `gcp/create-vm.sh` 把手動操作存成腳本；本章再往前一步，把腳本換成描述結果的設定檔。之後要重建整套環境，需要的就是這幾個 `.tf` 檔。
