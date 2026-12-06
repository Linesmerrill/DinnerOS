# Local development

## Prerequisites

| Tool | Version | Notes |
| --- | --- | --- |
| Go | 1.25+ | `go version` |
| Xcode | 26+ | includes `swift-format` and iOS 26 simulators |
| Docker Desktop | recent | runs local MongoDB |
| make | system | developer commands |
| Ruby + Bundler | 3.3 (CI) | only needed to run fastlane locally |

Optional: `mongosh` for inspecting the database, the Heroku CLI, and `gh`.

## First-time setup

```bash
cp .env.example .env
make mongo-up
```

`.env` is git-ignored. The defaults work against the docker-compose MongoDB.

> **Port clash:** if a MongoDB is already installed natively (for example, Homebrew
> `mongod` bound to `127.0.0.1:27017`), `localhost:27017` reaches it instead of the
> container. Either use that MongoDB, or move the container to another port:
>
> ```bash
> MONGO_HOST_PORT=27018 make mongo-up
> ```
>
> Then set `MONGODB_URI=mongodb://localhost:27018` in `.env`, and
> `MONGODB_TEST_URI=mongodb://localhost:27018` for integration tests. Integration
> tests only ever create and drop their own `dinneros_test_*` databases.

## Backend

```bash
make api-run
make api-test
make api-test-integration
make api-lint
make api-build
```

- `make api-run` loads `.env`, connects to MongoDB (it exits if MongoDB is
  unreachable), and listens on `PORT` (default 8080).
- `make api-test` runs unit tests. MongoDB integration tests skip unless
  `MONGODB_TEST_URI` is set.
- `make api-test-integration` sets `MONGODB_TEST_URI` to the docker-compose
  MongoDB and runs everything with the race detector. Each test uses and drops
  its own database. CI always runs the integration tests.

```bash
curl -s localhost:8080/health
```

```bash
curl -s localhost:8080/ready
```

To run the API and MongoDB in containers instead:

```bash
docker compose --profile api up --build
```

### Changing how steps read

The step reader (`internal/recipes`: names, amounts, notes, the checklist)
touches every recipe, so a change is checked three ways:

1. **Unit tests** for the phrasing being fixed.
2. **The corpus**: add the phrasing to `internal/recipes/testdata/step_corpus.json`
   (invented text only). `TestStepCorpus` renders every corpus recipe at every
   size and fails on any `CheckSteps` finding or missing expected phrase.
3. **A library scan** before and after: copy a library into a local database
   (never commit it), then run
   `SCAN_LIB=/tmp/before.txt SCAN_LIB_DB=scan_lib SCAN_LIB_HOUSEHOLD=<id> go test ./internal/recipes -run TestLibraryScan`
   on both sides of the change and diff the `.txt.texts` files. Review what
   moved; a lost amount is usually a regression.

In production, `instruction_findings` collects what reads wrong in members'
own recipes (see [api.md](api.md#cooking-instructions)); it's the list of
phrasings to add next.

### Checking recipe links on real sites

Page reading is tested on synthetic pages in `internal/recipes/testdata/pages`
(made-up recipes in each site's markup). To try real sites, run the live check.
It uses the network, so it's off in CI and in `make api-test`:

```bash
scripts/live-import-check.sh                                  # the Fry's link from build 115
scripts/live-import-check.sh https://example.com/some-recipe  # any links
LIVE_HTML=/tmp/page.html scripts/live-import-check.sh         # also read a saved page
```

Each link goes through the server's own fetch and reports how long it took and
what was read, or the message the app would show. Kroger and its other stores
(Fry's, Ralphs, King Soopers and the rest) answer `page_needs_phone` right away:
their pages only have the recipe after a browser runs them, so the app reads
them in its web view. To check what the server makes of such a page, open it in
Safari, copy the `<html>` element's outerHTML from the Web Inspector into a
file, and pass it as `LIVE_HTML`. Never commit a saved page.

The whole path on a simulator (phone web view, then the local API) is
`LiveImportQATests`, skipped unless asked for:

```
TEST_RUNNER_QA_LIVE_IMPORT=1 CONFIGS=large-light TESTS=LiveImportQATests scripts/qa-matrix.sh
```

Kroger's bot wall can refuse a whole network, a Mac and its simulators
included (Safari on the simulator shows a blank page). Then only a real phone
on another network can check it.

## iOS

Open the project in Xcode, choose the **DinnerOS** scheme, and run on an iPhone
simulator:

```bash
open ios/DinnerOS.xcodeproj
```

From the command line:

```bash
make ios-build
make ios-test
make ios-lint
make ios-fmt
```

Override the simulator with `IOS_DESTINATION`, for example
`make ios-test IOS_DESTINATION='platform=iOS Simulator,name=iPhone 17,OS=latest'`.

### Per-developer Xcode settings

Create `ios/Config/Local.xcconfig` (git-ignored) for settings that must not be
committed:

```text
DEVELOPMENT_TEAM = ABCDE12345
// Point a physical device at your Mac's API:
API_BASE_URL = http:/$()/192.168.1.20:8080
```

Debug builds default to `http://localhost:8080`, which works from the simulator.

### Developer sign-in from the simulator

Sign in with Apple needs a signed build and a real Apple ID, and Google sign-in
needs `GOOGLE_CLIENT_ID` on the API. For everyday simulator work, use the Debug-only
**Developer sign-in** button instead. It calls `POST /api/v1/auth/dev`.

1. Start the API with development login enabled:

   ```bash
   APP_ENV=development AUTH_DEV_LOGIN_ENABLED=true make api-run
   ```

   Or run it without `make`, on another port, against a throwaway database:

   ```bash
   APP_ENV=development AUTH_DEV_LOGIN_ENABLED=true PORT=18080 \
     MONGODB_URI=mongodb://localhost:27017 MONGODB_DATABASE=dinneros_dev \
     go -C api run ./cmd/server
   ```

2. If the API isn't on port 8080, point Debug builds at it in
   `ios/Config/Local.xcconfig`:

   ```text
   API_BASE_URL = http:/$()/localhost:18080
   ```

   The simulator shares the Mac's network, so `localhost` reaches the API.
   `NSAllowsLocalNetworking` allows plain HTTP to local addresses. A physical device
   needs the Mac's LAN IP instead.

3. Run the **DinnerOS** scheme (Debug), tap **Developer sign-in as Dev Simulator**,
   then open the **Household** tab. It shows that name and
   `dev-simulator@example.com` from `GET /api/v1/me`. **Sign Out** asks for
   confirmation and returns to the sign-in screen.

4. To sign in as somebody else, type a subject in the field under the button, or
   pick one from the menu beside it (`dev-simulator`, `rachel-sim`,
   `charlie-sim`). A subject the API hasn't seen creates a new user
   (`isNewUser: true`), which is how you reach a second household member's first
   run — invite them from the first account, then sign in as the second subject.
   The email and display name are derived from the subject (`rachel-sim` →
   `rachel-sim@example.com`, "Rachel Sim"); a user created before this change
   keeps the name it was created with, so an existing `dev-simulator` may still
   read "Simulator Developer".

The button only appears in Debug builds whose `AppEnvironment` is `development`.
It isn't compiled into Release. Without `AUTH_DEV_LOGIN_ENABLED=true`, the API
returns `404` and the app shows an inline error with **Try Again**.

The API uses an ephemeral signing key when `AUTH_TOKEN_SIGNING_KEY` is unset, so
restarting it invalidates access tokens. The app recovers through
`/auth/refresh`, because refresh tokens are stored in MongoDB. If you also drop
the database, the next request signs you out.

To clear a stored session from the simulator, sign out or delete the app. Keychain
items are removed with the app on the simulator.

### Households and invitation links from the simulator

With the development API running and the app signed in with **Developer sign-in**:

1. The app opens onboarding when the account has no household. **Create a
   Household** (the time zone defaults to the simulator's), or **Join with a Code**.
2. On the **Household** tab, **Invite Someone** creates an invitation and shows its
   code once. With `EMAIL_PROVIDER=log` (the development default) no email is sent,
   and the API logs the code but never the link or token.
3. To join as a second person, create another development user and accept the
   code with `curl` (replace the port and code):

   ```bash
   API=http://localhost:18080
   TOKEN=$(curl -s -X POST $API/api/v1/auth/dev -H 'Content-Type: application/json' \
     -d '{"subject":"dev-second","displayName":"Second Tester"}' | jq -r .accessToken)
   curl -s -X POST $API/api/v1/invitations/accept -H "Authorization: Bearer $TOKEN" \
     -H 'Content-Type: application/json' -d '{"code":"XXXXX-XXXXX"}'
   ```

   Pull to refresh the Household tab to see the new member.

Invitation emails link to `https://api.tlps.dev/invite#token=TOKEN`, a universal
link for `APP_LINK_DOMAIN` in `ios/Config/Shared.xcconfig`. The landing page's
button, and emails sent before universal links, use the custom scheme
`dinneros://` (`APP_URL_SCHEME`, which must match the API's `APP_URL_SCHEME`).
Open a custom-scheme link in the booted simulator with:

```bash
xcrun simctl openurl booted 'dinneros://invite?token=TOKEN'
```

A universal link opens the app only in a signed build whose Associated Domains
entitlement iOS has verified against the live apple-app-site-association file.
In an unsigned simulator build it opens Safari instead. The landing page for a
local API is at `http://localhost:8080/invite#token=TOKEN`.

The app checks the invitation with `POST /api/v1/invitations/preview`, then asks
before joining. Because the log email provider never prints tokens, a made-up
token exercises the progress state and "This invitation is no longer valid"; a
working link needs a real invitation email, or the code with **Join with a
Code**. To test a link that arrives while signed out, sign out, run the command,
then sign in: the prompt appears once the household loads.

### Design system

Every screen takes its look from `ios/DinnerOS/App/DesignSystem.swift` (build 120): colors
(`DS.Colors`), spacing (`DS.Space`), corner radii (`DS.Radius`), type (`DS.Typography`) and the
shared button styles. Use a token instead of a number; if no token fits, add one there rather
than a one-off.

- `.buttonStyle(.dsPrimary)`: the main action (filled). `.dsSecondary`: tinted. `.dsOutline`:
  an outline. `.dsTextLink`: accent text with a 44 pt tap target.
- Each has one fixed height per size: `.large` 50 pt (default) and `.small` 34 pt, both growing
  with Dynamic Type. `fullWidth: true` fills the row.
- Primary and secondary wrap the system prominent and bordered styles, so they keep the system
  look (Liquid Glass on iOS 26+). Never add a `.frame(minHeight:)` to a styled button's label:
  the system adds 30 pt around a large label, which is how the Face ID button came out 80 pt
  tall in build 119.
- The sign-in buttons (Face ID, Apple, Google) share `SignInButtonLabel`: Apple's own button
  sets the size, its title is 43% of its height (`DS.Typography.signInButton`), and each icon
  sits in a 20 pt slot. Google's "G" is the vector asset `GoogleG`.

### Adding files

`ios/DinnerOS/` and `ios/DinnerOSTests/` are synchronized folders. Create Swift
files in the right feature folder and Xcode picks them up automatically, with no
project edits.

## Working agreements

- Keep `main` green. CI runs on every push and pull request.
- Write tests for important logic before moving to the next phase. Never disable
  a failing test to get CI green.
- Make one coherent commit per logical change.
- Update the relevant `docs/` page when behavior or architecture changes.
- Never commit secrets, `.env`, or imported personal data (see README).

## Review checklist

- Accepting a suggestion always shows where it went (meal card, count, or confirmation), never nothing.
- Store-bought condiments are never suggested as homemade.
- A form with unsaved edits never closes on a swipe; pickers inside it push and come back with the data kept.

## UI QA matrix (under 30 minutes)

Every build's UI QA runs the 9 configs (iPhone 17 Pro Max, iPhone SE, iPad landscape, iPad
portrait; each in light and dark; plus iPhone Duo in light) with `scripts/qa-matrix.sh`. Since
build 118 (Xcode 27.2) the iPhones and the Duo run iOS 27.2 and the iPads iOS 26.4; the Duo runs
the screen tests only. The whole matrix must finish in
under 30 minutes. The standard:

1. **Parallel.** One simulator per config ("QA matrix <config>"), all 9 at once. The app is built
   once per API port (`build-for-testing`), then every config runs `test-without-building`.
   `PLAN_ONLY=1 scripts/qa-matrix.sh` prints which simulator runs which test and runs nothing.
   A second simulator per config (`FLOWS`) is off: on this Mac, 17 simulators ran every test 40
   to 70% slower and filled the disk, which crashed local Mongo once (build 118). The script stops
   every test when free space drops under 5 GB, and needs 25 GB to start (`ERASE=1` erases the
   QA simulators first).
2. **Coverage split.** Sweeps and both screen tests run on every config: they are how each screen
   looks. Since build 118, when iOS 27 made every test 10 to 15% slower, the short tests that ran
   on all 8 run on 3 or 4 (at least one iPhone and one iPad each), and the long flows (referral,
   invite link, AnyList) run on one iPhone and one iPad, since they check what a person does. Each
   device's tests are split between light and dark so every config finishes in about 28 minutes.
   Build 119 added the sign-in screen with Face ID on every config, the whole Face ID sign-in
   loop on one iPhone and one iPad, and `StartCookingQATests` on the Duo, both iPhone sizes and
   both iPads. `runs_on` in the script says where each test runs.
3. **Timeouts.** Each test has a 10-minute limit. A run with no output for 10 minutes is killed,
   its simulator restarted, and only that test retried once.
4. **Targeted reruns.** After a fix, rerun only what failed, never the whole matrix:
   `RERUN=<old OUT>/summary.txt OUT=<new folder> scripts/qa-matrix.sh` runs exactly the failed config
   and test pairs from that summary, or name them by hand:
   `CONFIGS="ipadL-light" TESTS="GoogleImagesPickerQATests" scripts/qa-matrix.sh`. Don't edit the script
   while a run is going: bash reads it as it runs.
5. **Local APIs** on local Mongo: 8082 and 8083, both with `REFERRAL_MAX_PER_30_DAYS=1000` and `AUTH_RATE_BURST=1000` (eight simulators sign in and
   out from one address, and the default of 10 at once turns them away with "Too many attempts").
   8083 also copies a small starter library into new households for `ReviewPathQATests`: make
   it with `scripts/qa-starter-library.sh http://localhost:8082` (it prints the household ID; run it
   again any time, it reuses the same one) and start 8083 with `STARTER_RECIPES_HOUSEHOLD_ID=<id>`.
   8082 also runs the App Review account (decision 752) for `ReviewAccountQATests`: export a test
   email and a fresh password in the shell that starts the API and runs the matrix, and
   `qa-matrix.sh` passes them to the test as `TEST_RUNNER_QA_REVIEW_EMAIL` and
   `TEST_RUNNER_QA_REVIEW_PASSWORD` (without them the test is skipped and the summary says so):

   ```bash
   export REVIEW_ACCOUNT_EMAIL=review@example.test
   export REVIEW_ACCOUNT_PASSWORD=$(openssl rand -base64 18)
   PORT=8082 PLUS_ENABLED=true ... go run ./api/cmd/server   # same shell, so it sees both
   ```

   The test signs in with email, checks the five seeded recipes and no starter library through
   the API, opens the purchase screen, and deletes the account so the next run is seeded again.
   It runs on one config only (iPad landscape, dark): there is one review account.
   Each invite that counts takes a free month code from the local pool (decision 755): the matrix
   seeds 200 made-up codes into each API at start through `POST /api/v1/plus/dev/offer-codes`
   (developer sign-in only), and `ReferralQATests` seeds a few itself when run alone.
6. **Report.** `summary.txt` lists each config and test as ok or FAILED with the first error, and
   the time. If a run goes past 30 minutes, say why from the logs before rerunning anything.

## Search the Web QA (Google Images)

Choose Photo › Search the Web shows Google Images for the recipe's name in a web view (build 124).
`GoogleImagesPickerQATests` points it at a stand-in results page on the local API instead
(`QA_IMAGE_SEARCH_URL`, debug builds only → `GET /api/v1/dev/image-search`, developer sign-in
only), so a pick is the same every run and never leaves the Mac. The page is laid out like
Google's: each photo an `<img>` in an `<a href="/imgres?imgurl=<full size>">`. It checks the
line and the search box, that a new search reloads the page, that a tap closes the sheet, and
through the API that the recipe's photo is our own upload at full size (1200 wide); photo 2's
full-size link is a web page, so its `data:` thumbnail (240 wide) is used instead.

## Referral QA on a local API

`ReferralQATests` invites a new household from the `dev-simulator` sharer every run, and a sharer
qualifies at most `REFERRAL_MAX_PER_30_DAYS` (3) referrals in any 30 days (decision 698). After
three runs the next invite stays pending and the test reports "No free month confirmation". For
local QA, start the API with `REFERRAL_MAX_PER_30_DAYS=1000`, or move the local database's
qualified referrals back past the 30 days before the run. Never on a shared or production database.
