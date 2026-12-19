# slack-notify

GitHub Action that keeps one Slack message per pipeline run up to date. Shared by all
our pipelines, so the message looks and behaves the same everywhere and is changed in
one place.

- At the start it posts "Pipeline running".
- At the end it rewrites that message with the outcome ("Deployed to Prod",
  "Failed in checks", "Passed, nothing deployed").
- Slack sends no notification for an edited message. A failure is therefore also
  answered in the thread of the message, shown in the channel and mentions `@channel`,
  which notifies everyone in it whatever their notification setting. A success only
  rewrites the message and keeps the channel quiet.
  `failure-mention` changes who is mentioned (`'<@U0123456789>'`, `'<!here>'`) or
  switches it off (`none`).
- A Slack outage or a missing token never fails the pipeline.

## Usage

```yaml
  notify-start:
    runs-on: ubuntu-latest
    if: github.event_name != 'pull_request'
    outputs:
      ts: ${{ steps.slack.outputs.ts }}
    steps:
      - uses: Backpapier/slack-notify@main
        id: slack
        with:
          mode: start
          token: ${{ secrets.SLACK_BOT_TOKEN }}
          channel: C0123456789 # #my-deploys

  notify:
    runs-on: ubuntu-latest
    needs: [notify-start, checks, deploy]
    if: always() && github.event_name != 'pull_request'
    steps:
      - uses: Backpapier/slack-notify@main
        with:
          mode: finish
          token: ${{ secrets.SLACK_BOT_TOKEN }}
          channel: C0123456789 # #my-deploys
          ts: ${{ needs.notify-start.outputs.ts }}
          needs: ${{ toJSON(needs) }}
          deploy-jobs: 'deploy=Prod'
```

`needs` of the `notify` job lists every job whose result counts. `deploy-jobs` names the
ones that deploy and how they are called in the message.

The Slack app needs the scopes `chat:write` and `chat:write.public`. Its bot token is a
secret of each repository that uses the action; this repository holds no secrets.

## Changing it

Pipelines use `@main`: what is pushed to `main` here is live in every pipeline on its
next run. `./test.sh` prints what would be sent for every case and sends nothing; it
runs on every push and pull request.
