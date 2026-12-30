# 補充N 用：把一批假任務送進 twse 佇列，讓監控圖表有東西可看
# 用法：uv run crawler/producer_monitoring_demo.py 60
import sys

from crawler.tasks import crawler

count = int(sys.argv[1]) if len(sys.argv) > 1 else 60

for i in range(count):
    crawler.apply_async(kwargs={"x": f"demo{i}"}, queue="twse")

print(f"sent {count} tasks to twse")
