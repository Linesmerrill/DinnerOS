# Working on DinnerOS

## Don't stop on a question

Never end a turn waiting on a question while there is queued work you can do.
Ask the question, state the default you'll use, and keep working on the next
item. Stop only when truly blocked: it needs credentials, money, an action on a
real device, or an irreversible decision.

End every turn with one line:

- `Continuing with <X>`, or
- `BLOCKED: <exact thing needed>`

## UI copy reads like a person wrote it

Every string a user sees (labels, helper text, empty states, buttons, alerts,
API error messages that reach the app) must be something a normal person would
say out loud: short, plain, human sentences. No internal model terms or jargon
("weeks shop", "provider", "handoff", "trip", field names, codes).

## Standing rules (every session, and the Claude GitHub Action)

- This repo is public. Never commit personal or household data, recipe names
  from real households, or anything copied from production. Counts only.
- Never read, print, commit or change secrets: tokens, keys, passwords, `.env`
  values, certificates. Repo secrets stay in GitHub's secret store.
- No production data changes. Production reads are read-only, and any
  migration or data fix needs Merrill's OK first.
- No App Store Connect submits: never submit for review, switch a version's
  build, or change its metadata or offers.
- Open a pull request for review. Never push to `main` from the Action.
