#!/usr/bin/env bash
# Dry run of every case: prints what would be sent and checks it, sends nothing.
set -euo pipefail
cd "$(dirname "$0")"

export SLACK_BOT_TOKEN=test SLACK_PRINT_PAYLOAD=1 SLACK_CHANNEL=CTEST
export GITHUB_REPOSITORY=acme/shop GITHUB_REF_NAME=main GITHUB_RUN_ID=1 GITHUB_SHA=0123456789abcdef
export COMMIT_SUBJECT=$'feat: <b>first</b> line\n\nbody' DEPLOY_JOBS="deploy=Prod"
OK='{"checks":{"result":"success"},"deploy":{"result":"success"},"notify-start":{"result":"success"}}'
BAD='{"checks":{"result":"failure"},"deploy":{"result":"skipped"}}'
NONE='{"checks":{"result":"success"},"deploy":{"result":"skipped"}}'
TS="$(($(date +%s) - 83)).000100"

check() { # name, expected lines "kind|text-prefix", actual output on stdin
  python3 -c '
import json, sys
name, expected = sys.argv[1], sys.argv[2:]
got = []
for line in sys.stdin:
    d = json.loads(line)
    kind = "update" if "ts" in d else ("reply+channel" if d.get("reply_broadcast") else "reply") if "thread_ts" in d else "post"
    got.append(kind + "|" + d["text"])
ok = len(got) == len(expected) and all(g.startswith(e) for g, e in zip(got, expected))
print(("ok   " if ok else "FAIL ") + name)
if not ok:
    print("  expected:", expected, "\n  got:     ", got)
    sys.exit(1)
' "$@"
}

./notify-slack.sh start | check "start posts" "post|shop (main): Pipeline running"
SLACK_MESSAGE_TS=$TS NEEDS_JSON=$OK ./notify-slack.sh finish \
  | check "success: update, quiet reply" "update|shop (main): Deployed to Prod" "reply|:white_check_mark: Deployed to Prod  ·  1m 2"
SLACK_MESSAGE_TS=$TS NEEDS_JSON=$BAD ./notify-slack.sh finish \
  | check "failure: update, reply shown in channel" "update|shop (main): Failed in checks" "reply+channel|<!channel> :distorted_face: Failed in checks"
SLACK_MESSAGE_TS=$TS NEEDS_JSON=$NONE ./notify-slack.sh finish \
  | check "nothing deployed" "update|shop (main): Passed, nothing deployed" "reply|"
SLACK_MESSAGE_TS= NEEDS_JSON=$OK ./notify-slack.sh finish | check "finish without start posts once" "post|shop (main): Deployed to Prod"
SLACK_MESSAGE_TS= NEEDS_JSON=$BAD ./notify-slack.sh finish | check "failure without start: mention in the message" "post|<!channel> shop (main): Failed in checks"
SLACK_MESSAGE_TS=$TS NEEDS_JSON=$BAD FAILURE_MENTION=none ./notify-slack.sh finish \
  | check "failure-mention none" "update|shop (main): Failed in checks" "reply+channel|:distorted_face: Failed in checks"
SLACK_MESSAGE_TS=$TS NEEDS_JSON=$BAD FAILURE_MENTION='<@U123>' ./notify-slack.sh finish \
  | check "failure-mention a person" "update|" "reply+channel|<@U123> :distorted_face:"

subject=$(./notify-slack.sh start | python3 -c 'import json,sys; print(json.load(sys.stdin)["attachments"][0]["blocks"][0]["text"]["text"])')
[[ "$subject" == *"feat: &lt;b&gt;first&lt;/b&gt; line" && "$subject" != *body* ]] && echo "ok   first line of the commit message, escaped" || { echo "FAIL subject: $subject"; exit 1; }

out=$(SLACK_BOT_TOKEN= ./notify-slack.sh start) && [[ "$out" == *"::warning"* ]] && echo "ok   no token: warning, exit 0" || { echo "FAIL no token"; exit 1; }
