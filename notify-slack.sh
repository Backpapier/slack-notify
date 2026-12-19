#!/usr/bin/env bash
# Keeps one Slack message per pipeline run up to date: "running" when the run
# starts, then the same message is rewritten with the outcome.
#
#   notify-slack.sh start    posts the message, writes its id to $GITHUB_OUTPUT (ts)
#   notify-slack.sh finish   rewrites it (or posts a new one if there is no id) and
#                            answers in its thread with the outcome
#
# Slack sends no notification for an edited message, so the outcome is also posted
# as a reply in the thread. A failure is shown in the channel as well, which is what
# triggers the notification; a success stays in the thread and keeps the channel quiet.
#
#   SLACK_BOT_TOKEN    bot token of the Slack app (secret); without it nothing happens
#   SLACK_CHANNEL      channel id
#   SLACK_MESSAGE_TS   finish: id of the message from "start"
#   NEEDS_JSON         finish: toJSON(needs), the result of every other job
#   DEPLOY_JOBS        finish: "job=label" pairs, e.g. "deploy-staging-deploio=Staging"
#   FAILURE_MENTION    finish: who is mentioned when the run failed, default "<!channel>".
#                      A mention notifies whatever the channel's notification setting
#                      is. "none" switches it off.
#   COMMIT_SUBJECT     commit message; its first line is shown. Without it the script
#                      asks git (needs a checkout) and falls back to the short SHA.
#
# A Slack outage never fails the pipeline.
set -uo pipefail

MODE="${1:-}"
case "$MODE" in start|finish) ;; *) echo "usage: notify-slack.sh start|finish" >&2; exit 2 ;; esac

if [ -z "${SLACK_BOT_TOKEN:-}" ]; then
  echo "::warning title=Slack::No Slack token given (secret SLACK_BOT_TOKEN missing in this repository?), no Slack message."
  exit 0
fi

MODE="$MODE" python3 - <<'PY' || echo "Slack notification failed, ignoring."
import json, os, subprocess, sys, time, urllib.request

mode = os.environ["MODE"]
api = os.environ.get("SLACK_API_URL", "https://slack.com/api").rstrip("/")
channel = os.environ.get("SLACK_CHANNEL", "")
ts = os.environ.get("SLACK_MESSAGE_TS", "").strip()

repo = os.environ.get("GITHUB_REPOSITORY", "").split("/")[-1]
branch = os.environ.get("GITHUB_REF_NAME", "")
sha = os.environ.get("GITHUB_SHA", "")
server = os.environ.get("GITHUB_SERVER_URL", "https://github.com")
run_url = f"{server}/{os.environ.get('GITHUB_REPOSITORY', '')}/actions/runs/{os.environ.get('GITHUB_RUN_ID', '')}"
subject = (os.environ.get("COMMIT_SUBJECT") or "").strip().split("\n")[0].strip()
if not subject:
    try:
        subject = subprocess.run(["git", "log", "-1", "--format=%s", sha], capture_output=True, text=True, timeout=10).stdout.strip()
    except Exception:
        subject = ""
subject = subject.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")[:120]

# Layout: a coloured bar carries the status, the first line says what happened,
# the small grey line below holds the details. No large emoji.
GREY, GREEN, RED = "#9ca3af", "#2eb67d", "#e01e5a"
failed = []
if mode == "start":
    color, emoji, status, took = GREY, ":hourglass_flowing_sand:", "Pipeline running", ""
else:
    needs = json.loads(os.environ.get("NEEDS_JSON") or "{}")
    labels = dict(p.split("=", 1) for p in os.environ.get("DEPLOY_JOBS", "").split() if "=" in p)
    results = {job: info.get("result", "") for job, info in needs.items() if not job.startswith("notify")}
    failed = sorted(job for job, r in results.items() if r in ("failure", "cancelled"))
    deployed = [labels[job] for job in labels if results.get(job) == "success"]
    took = ""
    if ts:
        seconds = max(0, int(time.time() - float(ts)))
        took = f"{seconds // 60}m {seconds % 60:02d}s"
    if failed:
        color, emoji = RED, ":distorted_face:"
        status = "Failed in " + ", ".join(labels.get(j, j) for j in failed)
    elif deployed:
        color, emoji, status = GREEN, ":white_check_mark:", "Deployed to " + ", ".join(deployed)
    else:
        color, emoji, status = GREEN, ":white_check_mark:", "Passed, nothing deployed"

details = [f"{emoji} {status}"]
if took:
    details.append(took)
details.append(f"<{run_url}|View pipeline>")
blocks = [
    {"type": "section", "text": {"type": "mrkdwn", "text": f"*{repo}*  `{branch}`\n{subject or sha[:7]}"}},
    {"type": "context", "elements": [{"type": "mrkdwn", "text": "  ·  ".join(details)}, {"type": "mrkdwn", "text": f"`{sha[:7]}`"}]},
]
body = {
    "channel": channel,
    # Fallback for notifications and screen readers.
    "text": f"{repo} ({branch}): {status}",
    "attachments": [{"color": color, "blocks": blocks}],
    "unfurl_links": False,
}
# A failure mentions the channel: that notifies everyone in it, whatever their
# notification setting. In a thread a mention only counts when the reply is also
# shown in the channel, which is the case for failures (reply_broadcast).
mention = os.environ.get("FAILURE_MENTION", "").strip() or "<!channel>"
mention = "" if not failed or mention.lower() == "none" else mention + " "
method = "chat.postMessage"
if mode == "finish" and ts:
    method, body["ts"] = "chat.update", ts
else:
    # No message to answer to: the mention goes into the message itself.
    body["text"] = mention + body["text"]
calls = [(method, body)]
if method == "chat.update":
    calls.append(("chat.postMessage", {
        "channel": channel,
        "thread_ts": ts,
        "text": mention + "  ·  ".join(details),
        "reply_broadcast": bool(failed),
        "unfurl_links": False,
    }))

if os.environ.get("SLACK_PRINT_PAYLOAD"):
    for _, payload in calls:
        print(json.dumps(payload))
    sys.exit(0)


def send(method, payload):
    request = urllib.request.Request(f"{api}/{method}", data=json.dumps(payload).encode(), method="POST")
    request.add_header("Authorization", "Bearer " + os.environ["SLACK_BOT_TOKEN"])
    request.add_header("Content-Type", "application/json; charset=utf-8")
    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            answer = json.loads(response.read())
    except Exception as error:
        print(f"::warning title=Slack::Message not sent, Slack is not reachable ({type(error).__name__}).")
        return None
    if not answer.get("ok"):
        print(f"::warning title=Slack::Message not sent, Slack answered \"{answer.get('error')}\" (channel {channel}).")
        return None
    return answer


answer = send(*calls[0])
if answer is None:
    sys.exit(0)
print(f"Slack message {'updated' if method == 'chat.update' else 'posted'}.")
if mode == "start" and os.environ.get("GITHUB_OUTPUT"):
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        out.write(f"ts={answer.get('ts', '')}\n")
for extra in calls[1:]:
    if send(*extra) is not None:
        print("Outcome posted in the thread.")
PY
exit 0
