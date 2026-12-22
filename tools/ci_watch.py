# -*- coding: utf-8 -*-
"""盯住某次提交触发的 Build IPA 运行直到结束，打印每个任务（装包 / 界面截图）的步骤结果和产物。

开发机没有 GitHub token：这里只用匿名 API（每个 IP 每小时 60 次），所以间隔放在 75 秒，
撞到限流就等 5 分钟。用法（仓库根目录）：python -I tools/ci_watch.py <提交前缀>"""
import json
import sys
import time
import urllib.request

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass

REPO = "BeanJelly/FamilyBills"
if len(sys.argv) < 2:
    sys.exit(__doc__)
SHA = sys.argv[1]


def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "curl/8", "Cache-Control": "no-cache"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read().decode("utf-8"))


def find_run():
    data = get(f"https://api.github.com/repos/{REPO}/actions/runs?per_page=15")
    for run in data.get("workflow_runs") or []:
        if (run.get("head_sha") or "").startswith(SHA):
            return run
    return None


run = None
for attempt in range(1, 25):
    try:
        run = find_run()
    except Exception as exc:  # noqa: BLE001
        print(f"查询失败（第 {attempt} 次）：{exc}", flush=True)
        run = None
    if run is not None:
        break
    time.sleep(40)

if run is None:
    print("没有找到这次提交触发的运行", flush=True)
    sys.exit(1)

run_id = run["id"]
print(f"运行 #{run['run_number']}（id {run_id}）：{run['status']}", flush=True)
prev = None
while True:
    try:
        cur = get(f"https://api.github.com/repos/{REPO}/actions/runs/{run_id}")
    except Exception as exc:  # noqa: BLE001
        print(f"查询失败：{exc}；5 分钟后再查", flush=True)
        time.sleep(300)
        continue
    state = f"{cur.get('status')} {cur.get('conclusion')}"
    if state != prev:
        print(f"状态：{state}", flush=True)
        prev = state
    if cur.get("status") == "completed":
        break
    time.sleep(75)

failed = False
try:
    jobs = get(f"https://api.github.com/repos/{REPO}/actions/runs/{run_id}/jobs?per_page=100")
    checks = []
    for job in jobs.get("jobs") or []:
        print(f"JOB {job['name']}：{job.get('conclusion')}（{job.get('started_at')} → {job.get('completed_at')}）", flush=True)
        for step in job.get("steps") or []:
            if step.get("conclusion") not in ("skipped",):
                print(f"  {step['name']}：{step.get('conclusion')}", flush=True)
        if not job.get("steps"):
            print("  （没有任何步骤执行——多半是没抢到 runner）", flush=True)
        if job.get("conclusion") not in ("success", "skipped", None):
            failed = True
        checks.append(job["id"])
    for check in checks:
        try:
            annotations = get(f"https://api.github.com/repos/{REPO}/check-runs/{check}/annotations")
        except Exception as exc:  # noqa: BLE001
            print(f"读取注释失败：{exc}", flush=True)
            continue
        for ann in annotations:
            print(f"注释 [{ann['annotation_level']}] {ann['message'][:200]}", flush=True)
    arts = get(f"https://api.github.com/repos/{REPO}/actions/runs/{run_id}/artifacts")
    for art in arts.get("artifacts") or []:
        print(f"产物：{art['name']}（{art['size_in_bytes']} 字节，{art['expires_at']} 过期）", flush=True)
except Exception as exc:  # noqa: BLE001
    print(f"读取结果明细失败：{exc}", flush=True)
print(f"最终结果：{prev}", flush=True)
# CI 失败时以非零退出：调用方（脚本 / 盯 CI 的 worker）不该靠肉眼分辨最后一行
if failed or "failure" in (prev or "") or "cancelled" in (prev or ""):
    sys.exit(1)
