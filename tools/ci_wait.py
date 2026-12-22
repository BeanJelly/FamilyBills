#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""等某次提交触发的 Build IPA 运行结束，打印各个任务（编译 + 单测 / 回传失败日志 / 发布安装包）每一步的结果。

给值班的 worker 用：单次最多等 9 分钟（没结束就用退出码 3 返回，过一会儿再跑一次），
每 3 分钟才查一次——匿名 API 每个 IP 每小时只有 60 次，查得勤会把额度用光。

用法（仓库根目录）：python -I -X utf8 tools/ci_wait.py <提交前缀> [最多等几分钟，默认 9]
退出码：0 = 运行已结束且成功；1 = 运行已结束但失败，或没找到运行 / 查询失败；3 = 还没结束。
注意：编译失败时，被跳过的发布任务也会打印「没有任何步骤执行」——那不是没抢到 runner。
没抢到 runner 的表现是某个任务（build 或 UI screenshots，运行 #69 / #73 / #75 各遇到过一次）自己
cancelled、排队约 15 分钟、没有任何步骤，其余任务照常完成，代码没问题。
遇到这种情况时，「Retry when no runner」工作流会在整轮运行结束后自动重跑那个任务（编译任务、截图任务
都管，最多试到第 48 次、约 12 小时）——所以本脚本打印 failure 之后，运行可能过一两分钟又回到 in_progress，
再跑一次本脚本确认；最终结果那一行写着「第 N 次尝试」，没到第 48 次就不算终局。
只认「Build IPA」这一个工作流的运行：同一个提交还会触发「Retry when no runner」，别把它自己的 success
当成了构建成功。
空提交（--allow-empty）不会触发带 paths-ignore 的 push 工作流，重触发请改任意非忽略文件。"""
import json
import sys
import time
import urllib.request

REPO = "BeanJelly/FamilyBills"
WORKFLOW = "Build IPA"  # 同一个提交还会触发别的工作流（Retry when no runner），只盯这一个
LIMIT_SECONDS = int(float(sys.argv[2]) * 60) if len(sys.argv) > 2 else 9 * 60
INTERVAL = 180
if hasattr(sys.stdout, "buffer"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")


def get(url):
    request = urllib.request.Request(url, headers={"User-Agent": "curl/8", "Cache-Control": "no-cache"})
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.loads(response.read().decode("utf-8"))


def say(text):
    print(text, flush=True)


def summary(run_id):
    try:
        jobs = get(f"https://api.github.com/repos/{REPO}/actions/runs/{run_id}/jobs?per_page=100")
        job_list = jobs.get("jobs") or []
        if not job_list:
            say("（没有查到任何任务）")
            return
        failed_jobs = []
        # 有没有失败 / 被取消的任务：被跳过的任务是因为它们，还是因为条件本来就不满足
        broken = any(job.get("conclusion") in ("failure", "cancelled", "timed_out") for job in job_list)
        for job in job_list:
            say(f"任务 {job['name']}：{job.get('conclusion')}（{job.get('started_at')} → {job.get('completed_at')}）")
            for step in job.get("steps") or []:
                if step.get("conclusion") not in ("skipped", None) or step.get("status") == "in_progress":
                    say(f"  {step['name']}：{step.get('status')} / {step.get('conclusion')}")
            if not job.get("steps"):
                if job.get("conclusion") == "skipped":
                    say("  （被跳过：" + ("它依赖的任务失败或被取消了）" if broken
                        else "按条件跳过——例如这次推送只改了 CI / 工具 / 测试，不发版、不递增版本号）"))
                else:
                    say("  （没有任何步骤执行——没抢到 runner；自动重试工作流会在一两分钟后重跑它，最多试到第 48 次）")
            if job.get("conclusion") not in ("success", "skipped", None):
                failed_jobs.append(job)
        # 失败任务的注释逐个取（不只取排在最前面的那个）：真正的报错往往在编译任务里，
        # 截图 / 发布任务排在它后面却各自有自己的注释
        for job in failed_jobs:
            try:
                annotations = get(f"https://api.github.com/repos/{REPO}/check-runs/{job['id']}/annotations")
            except Exception as exc:  # noqa: BLE001
                say(f"（读取任务 {job['name']} 的注释失败：{exc}）")
                continue
            for item in annotations:
                say(f"注释 [{item['annotation_level']}] {item['message'][:200]}")
    except Exception as exc:  # noqa: BLE001
        say(f"（读取明细失败：{exc}）")


def nap(seconds: int) -> None:
    """出错后的等待也别超过总时限：到点就交给主循环按超时退出"""
    remaining = LIMIT_SECONDS - (time.time() - started)
    time.sleep(max(1, min(seconds, int(remaining))))


if len(sys.argv) < 2:
    sys.exit(__doc__)
sha = sys.argv[1]
started = time.time()
run_id = None
query_failures = 0
while True:
    try:
        runs = get(f"https://api.github.com/repos/{REPO}/actions/runs?per_page=8")
        match = next((r for r in runs.get("workflow_runs") or []
                      if (r.get("head_sha") or "").startswith(sha) and r.get("name") == WORKFLOW), None)
        query_failures = 0
    except Exception as exc:  # noqa: BLE001
        # 匿名 API 偶发的限流 / 网络抖动：短暂重试两次再放弃，别一击就退
        query_failures += 1
        if query_failures >= 3 or time.time() - started > LIMIT_SECONDS:
            say(f"查询失败（第 {query_failures} 次）：{exc}")
            sys.exit(1)
        say(f"查询失败（第 {query_failures} 次，稍后重试）：{exc}")
        nap(30)
        continue
    if match is not None:
        run_id = match["id"]
        break
    if time.time() - started > LIMIT_SECONDS:
        say(f"还没登记提交 {sha} 触发的运行（推送后通常几十秒内出现）。")
        say("推送已经过去十几分钟的话：多半是这次提交的信息里带了跳过构建的标记（正文里提到也算），"
            "GitHub 就不会为这次推送触发构建。确认：git log -1 --format=%B <提交> | python -I -X utf8 tools/check_commit_msg.py -")
        sys.exit(3)
    time.sleep(INTERVAL)

say(f"运行 #{match['run_number']}（id {run_id}）：{match['html_url']}")
while match.get("status") != "completed":
    if time.time() - started > LIMIT_SECONDS:
        say(f"还没结束：{match.get('status')}（已等 {int((time.time() - started) // 60)} 分钟，稍后再跑一次）")
        sys.exit(3)
    time.sleep(INTERVAL)
    try:
        match = get(f"https://api.github.com/repos/{REPO}/actions/runs/{run_id}")
    except Exception as exc:  # noqa: BLE001
        say(f"查询失败：{exc}；等几分钟再查")
        nap(300)

say(f"最终结果：{match.get('status')} / {match.get('conclusion')}（{match.get('name')}，第 {match.get('run_attempt')} 次尝试）")
summary(run_id)
sys.exit(0 if match.get("conclusion") == "success" else 1)
