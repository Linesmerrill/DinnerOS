#!/usr/bin/env python3
"""Publishes a build's QA screenshots for Hark's review (docs/deployment.md, "Screenshot review").

    scripts/qa-screenshots.py 120 /path/to/qa-run [/path/to/rerun ...]

Takes the screenshots from the QA matrix results (scripts/qa-matrix.sh OUT folders; for a config
and test in more than one, the last folder wins, so pass reruns after the full run), writes one
PNG per screen per config plus manifest.json, zips them, attaches the zip to a temporary draft
release, and runs the "QA screenshots" workflow, which publishes the artifact
qa-screenshots-<build> and deletes the draft. Prints "SCREENSHOTS READY build <n>, run <id>".
Nothing is committed. Set DRY_RUN=1 to stop after writing the folder and zip.
"""
import calendar
import collections
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

REPO = "Linesmerrill/DinnerOS"
# The tests whose screenshots are screens: the tab sweeps, the deeper screens and sheets, the
# sign-in screen with and without Face ID, and Start Cooking on a scrolled recipe.
TESTS = ("AppSweepQATests", "ScreensQATests", "testSignInScreenWithFaceID", "StartCookingQATests",
         "testComingBackFromTheBackgroundNeverAsksForFaceID", "ShopComponentQATests", "ShopPrepQATests",
         "MenuCardsQATests", "ShopSameAsQATests",
          "ChangeProductQATests", "MealCardSuggestionQATests", "GoogleImagesPickerQATests",
          "VersionAndBetaQATests", "NoStoreListQATests", "SharedRecipeHideQATests", "LeftoversQATests",
          "QuickActionQATests", "ExpiredPantryQATests", "PrepPutAwayQATests", "RecipeCardQATests",
          "AppearanceQATests")
# Screens every config must have.
REQUIRED = ("Sign-in", "Sign-in › Face ID", "Menu", "Menu › By Day", "Shop", "Pantry", "Pantry › Add an Item",
            "Household", "Plus paywall",
            # The cooking screen's steps, on a phone's Steps tab or an iPad's steps column (build 122
            # round 4, Hark's item 15b: the iPads had none).
            "Start Cooking › Steps",
            # Nov 22's three, in every config since Hark's build 122 round 4 review (item 1).
            "Face ID › Back from the background", "Shop › Sauce with every item had", "Shop › Freeze card",
            # Both recipe pages scroll everywhere, the upright iPad included (the same review).
            "Recipe page › typed by hand › scrolled", "Recipe page › imported › scrolled",
            # Your Meals with no empty band under the cards (build 123, Merrill's Nov 22 Menu).
            "Menu › Your Meals at rest",
            # The cooking screen with a recipe's photo and its whole ingredient list (Merrill's
            # Nov 23 iPad report: a blank band for the photo and rows missing on TestFlight 120).
            "Cooking › a recipe with a photo",
            # The end of the cooking list for both recipes, and Your Meals with a meal made, in
            # every config (Hark's build 123 review, items 3 and 10).
            "Cooking › imported › end of ingredients", "Cooking › typed by hand › end of ingredients",
            "Menu › Your Meals with a meal made",
            # Pantry's Butter and Shop's Cream Sauce Base flour, so their percent and amount can be
            # checked in every config (Hark's build 121 review, item 18). The sweep scrolls each
            # up near the top in every config, so the shot always differs from the tab's.
            "Pantry › scrolled to Butter", "Shop › scrolled to Flour",
            # By Day at its Saturday, the typed recipe's Ingredients tab at its end, and a dish's
            # Save Some for Later with an ingredient skipped there and used later in the week, in
            # every config (Hark's build 121 review, round 4, items 2 and 3), and that tab's middle,
            # so every row's thumbnail is in some shot (Hark's qa/124 review, item 5).
            # An expired pantry item is bought again and says Expired (Merrill's 1.0 report).
            "Shop › Expired sour cream is on the list", "Pantry › Expired sour cream says Expired",
            "Menu › By Day › Saturday", "Recipe page › typed by hand › Ingredients › end",
            "Recipe page › typed by hand › Ingredients › middle",
            "Start Cooking › an ingredient skipped here and used later",
            # The steps brought down to Step 3 beside "Start Cooking › Steps" at rest, and the middle
            # of the typed recipe's cooking list, where its top and end leave rows between them
            # (Hark's review, build 121 round 2, items 1 and 6: Basil Pesto on the Duo).
            "Start Cooking › Steps scrolled", "Cooking › typed by hand › middle of ingredients",
            # The imported recipe's middle too, and its recipe page's Ingredients end and middle
            # (Hark's build 123 review, round 2, item 9).
            "Cooking › imported › middle of ingredients",
            "Recipe page › imported › Ingredients › end", "Recipe page › imported › Ingredients › middle",
            # What sits under a bottom fade as a screen opens, seen whole in a shot of its own
            # (Hark's build 121 round 2 review, item 2): the end of Account (where Account fits on
            # the screen, the same screen as it opens: an allowed look-alike), and the freeze card
            # screen's two cards brought up under the week bar (each left out where an earlier
            # shot already shows its card whole: SHOWN_IN). The typed recipe's Add Nutrition
            # shows whole in its Nutrition shot, so its More menu has no end shot.
            "Face ID › Back from the background › end", "Shop › Freeze card › order",
            "Shop › Freeze card › this week’s cost",
            # The starter's Ingredients end, in every config where the list doesn't fit under its
            # heading (Hark's build 123 review, round 9, item 10, and round 10, item 7: SHOWN_IN).
            "Recipe page › starter (Shared Recipes) › Ingredients › end",
            # The version line copied, and Join the Beta, in every config (Merrill, Nov 30). The
            # version's number changes each build; nothing compares it.
            "Household › Version copied", "Household › Account › Join the Beta",
            # A household with no store (Merrill, Nov 30): Send List at the top of Shop and its
            # ways to send, Add to List from a Menu card and a recipe page, and the faster ways to
            # add a recipe, in every config (NoStoreListQATests).
            "Shop › Send List with no store", "Send List", "Send List › Share sheet",
            # And with a store: Send List near the top of Shop for every household, in view as Shop
            # opens (Merrill and Hark, build 124: under a store household's list it was hard to find).
            "Shop › Send List with a store",
            # Picking a recipe's photo from the web, both screens (GoogleImagesPickerQATests).
            "Web Photos 01 Search results", "Web Photos 02 Recipe with the picked photo",
            "Send List › Reminders is off", "Send List › Reminders › Pick a list",
            "Menu › card › Add to List", "Menu › Added to the list",
            "Add a Recipe › Copied link", "Add a Recipe › Pasted link read", "Write Your Own › Type Several",
            "Write Your Own › Typed ingredients", "Recipe page › More › Add to List",
            "Recipe page › Added to the list",
            # Hide and Report and Hide in Shared Recipes, Household > Hidden Recipes with Unhide
            # and empty, and a photo the explicit-image check held back, in every config
            # (SharedRecipeHideQATests, Merrill, Nov 30).
            "Shared Recipes › photo held back", "Shared Recipes › More › Hide", "Shared Recipes › Hidden",
            "Shared Recipes › Report and Hide reasons", "Shared Recipes › Reported", "Household › Hidden Recipes",
            "Household › Hidden Recipes › empty",
            # Keep leftovers or not, from each place it's set (LeftoversQATests, Merrill, Nov 30).
            "Household › Leftovers",
            "Household › Leftovers › one removed", "Shop › Leftovers",
            "Put the Groceries Away › Keep what’s left?", "Pantry › Keep what’s left?",
            "Pantry › item › Leftovers", "Made › Some is left",
            # Where each Home Screen quick action lands (QuickActionQATests, Merrill, Nov 30).
            "Quick action › Tonight’s Dinner", "Quick action › Tonight’s Dinner › nothing planned",
            "Quick action › Add a Recipe", "Quick action › Search Meals",
            # Household's version line in view, in every config, so a shot can be matched to a
            # phone (Hark's build 123 review, round 12: the SE had none). Where Household fits,
            # its own shot shows the line (SHOWN_IN; the sweep checks it's there).
            "Household › Version")


def twin_mismatches(files):
    """Each light config whose published files differ from its dark twin's ("large-light" and
    "large-dark"), given config -> set of file names: light and dark take the same shots at the
    same places (Hark's build 123 review, round 9, item 10). A config with no twin is left to the
    coverage check."""
    problems = []
    for light in sorted(c for c in files if c.endswith("-light")):
        dark = light[:-len("light")] + "dark"
        if dark not in files:
            continue
        only_light, only_dark = sorted(files[light] - files[dark]), sorted(files[dark] - files[light])
        if only_light:
            problems.append(f"{light} has what {dark} doesn't: {', '.join(only_light)}")
        if only_dark:
            problems.append(f"{dark} has what {light} doesn't: {', '.join(only_dark)}")
    return problems


# Required screens the test leaves out where a shot it already kept shows all of it, each with the
# shots that can stand in (Hark's build 123 review, round 10, item 7: an end or card shot that
# repeats the shot before it is dropped, not allowed as a look-alike). The UI tests decide from the
# layout, which is the same in light and dark, and check every row they leave out is whole and
# clear in the shot that stands in; the twin check catches a decision that differs.
SHOWN_IN = {
    "Shop › Freeze card › order": ("Shop › Freeze card",),
    "Shop › Freeze card › this week’s cost": ("Shop › Freeze card › order", "Shop › Freeze card"),
    "Recipe page › starter (Shared Recipes) › Ingredients › end": (
        "Recipe page › starter (Shared Recipes) › Ingredients",),
    # Where Join the Beta only comes up at Account's end (VersionAndBetaQATests).
    "Household › Account › Join the Beta": ("Face ID › Back from the background › end",),
    "Household › Version": ("Household",),
}


def missing_screens(config, screens):
    """The required screens `config` ("small-dark") lacks, given the screen names it has. Every
    config must have the same set (Hark's build 123 review, item 3), less a screen whose content
    a shot in SHOWN_IN already shows."""
    return [r for r in REQUIRED if r not in screens and (config, r) not in COVERAGE_EXCEPTIONS
            and not any(s in screens for s in SHOWN_IN.get(r, ()))]


def shown_elsewhere(screens):
    """The SHOWN_IN screens left out of a config that has `screens`, each with the shot that
    stands in for it, for the review to see."""
    return [(r, next(s for s in SHOWN_IN[r] if s in screens)) for r in SHOWN_IN
            if r not in screens and any(s in screens for s in SHOWN_IN[r])]


# Required screens a config may lack, each with its reason. None since Hark's build 123 review
# (item 3): every config has the same set. The typed recipe has a description, so its page scrolls
# on the upright iPad too, and MenuCardsQATests runs in every config.
COVERAGE_EXCEPTIONS: dict = {}
DEVICES = {
    "large": ("iPhone 17 Pro Max", "portrait"),
    "small": ("iPhone SE", "portrait"),
    "duo": ("iPhone Duo cover screen", "portrait"),
    "ipadL": ("iPad", "landscape"),
    "ipadP": ("iPad", "portrait"),
}


def run(*args, **kw):
    return subprocess.run(args, check=True, text=True, capture_output=True, **kw).stdout


def clean_png(path, landscape):
    """Drops EXIF and XMP chunks (an iPad landscape shot once carried an EXIF rotation that showed
    it sideways, build 120) and checks the image is the right way round. Returns (width, height)."""
    data = open(path, "rb").read()
    out, i = data[:8], 8
    width = height = 0
    while i < len(data):
        n = int.from_bytes(data[i:i + 4], "big")
        kind = data[i + 4:i + 8]
        if kind == b"IHDR":
            width = int.from_bytes(data[i + 8:i + 12], "big")
            height = int.from_bytes(data[i + 12:i + 16], "big")
        if kind not in (b"eXIf", b"iTXt"):
            out += data[i:i + 12 + n]
        i += 12 + n
    open(path, "wb").write(out)
    if landscape and width < height:
        raise SystemExit(f"{path} is {width}x{height}: a landscape screenshot must be wider than tall")
    return width, height


def slug(text):
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")[:80] or "screen"


def screen_and_detail(label):
    """The screen an attachment shows and what it shows it with: "Start Cooking › an ingredient
    skipped here and used later (Cilantro)" is that screen with cilantro skipped (Hark's build 123
    review). The detail goes in the manifest; the screen name, its file name and the coverage
    check stay the same from build to build. A trailing "(light)" or "(dark)" is the appearance,
    which the config already says."""
    screen = re.sub(r"\s*\((light|dark)\)$", "", label).strip()
    detail = ""
    m = re.match(r"^(.*\S)\s+\(([^()]+)\)$", screen)
    if m and m.group(1) in REQUIRED:
        screen, detail = m.group(1), m.group(2).strip()
    return screen, detail


def results(folders):
    """(config, test) -> xcresult path, later folders winning."""
    found = {}
    for folder in folders:
        for name in sorted(os.listdir(folder)):
            if not name.endswith(".xcresult") or not any(t in name for t in TESTS):
                continue
            config = "-".join(name.split("-")[:2])
            if config.split("-")[0] not in DEVICES:
                continue
            test = name[len(config) + 1 : -len(".xcresult")]
            found[(config, test)] = os.path.join(folder, name)
    return found


def failed_tests(folders):
    """The config and test of every test whose last result in the matrix summaries failed. A
    rerun folder passed later replaces the earlier result, as for the screenshots."""
    verdicts = {}
    for folder in folders:
        try:
            lines = open(os.path.join(folder, "summary.txt")).read().splitlines()
        except FileNotFoundError:
            continue
        for line in lines:
            m = re.match(r"^(\S+) (\S+): (ok|FAILED)\b", line)
            if m:
                verdicts[(m.group(1), m.group(2))] = m.group(3)
    return sorted(f"{c} {t}" for (c, t), v in verdicts.items() if v == "FAILED")


def wrong_build(build, folders):
    """The folders whose app was built with another number, or with none recorded (before
    build 121). TestFlight numbers builds itself (Hark, Nov 23), and the screenshots are matched
    to a phone by the number Household shows."""
    wrong = []
    for folder in folders:
        try:
            recorded = open(os.path.join(folder, "build-number")).read().strip()
        except OSError:
            recorded = "none"
        if recorded != build:
            wrong.append(f"{folder}: built as {recorded}")
    return wrong


def source_commit(folders):
    """The one commit every run was built from, or exits: runs from different commits, or with
    changes not committed, don't show any one build's code (Hark's qa/124 review, item 1)."""
    commits = {}
    for folder in folders:
        try:
            commits[folder] = open(os.path.join(folder, "source-commit")).read().strip()
        except OSError:
            commits[folder] = "none"
    bad = [f"{f}: {c}" for f, c in commits.items() if c == "none" or c.endswith("+changes")]
    if bad:
        print("\n".join(bad), file=sys.stderr)
        sys.exit("these runs weren't built from a commit: commit, then rerun")
    if len(set(commits.values())) > 1:
        print("\n".join(f"{f}: {c}" for f, c in commits.items()), file=sys.stderr)
        sys.exit("these runs were built from different commits")
    return next(iter(commits.values()))


def main():
    if len(sys.argv) < 3 or not sys.argv[1].isdigit():
        sys.exit(__doc__)
    build, folders = sys.argv[1], sys.argv[2:]
    # A failed test (the sweep's Menu, loading and blank-band checks among them) blocks the set,
    # and with it the TestFlight push that waits on it (Merrill, Nov 22: "this cannot happen
    # again").
    wrong = wrong_build(build, folders)
    if wrong:
        print("\n".join(wrong), file=sys.stderr)
        sys.exit(f"these runs weren't built as {build}: rerun with BUILD_NUMBER={build}")
    commit = source_commit(folders)
    failed = failed_tests(folders)
    if failed:
        print("\n".join(failed), file=sys.stderr)
        sys.exit(f"{len(failed)} test(s) failed: rerun them (RERUN=) and pass the rerun folder after the run")
    work = tempfile.mkdtemp(prefix=f"qa-screenshots-{build}-")
    out = os.path.join(work, f"qa-screenshots-{build}")
    os.makedirs(out)
    manifest, seen = [], set()
    for (config, test), path in sorted(results(folders).items()):
        export = os.path.join(work, "export", f"{config}-{test}")
        os.makedirs(export)
        subprocess.run(
            ["xcrun", "xcresulttool", "export", "attachments", "--path", path, "--output-path", export],
            capture_output=True)
        try:
            attachments = json.load(open(os.path.join(export, "manifest.json")))
        except (OSError, ValueError):
            print(f"no screenshots in {path}", file=sys.stderr)
            continue
        device, orientation = DEVICES[config.split("-")[0]]
        appearance = config.split("-")[1]
        for entry in attachments:
            for a in sorted(entry.get("attachments", []), key=lambda a: a.get("timestamp", 0)):
                if not a.get("exportedFileName", "").endswith(".png"):
                    continue
                label = a.get("suggestedHumanReadableName", "")
                label = re.sub(r"_\d+_[0-9A-F-]+\.png$", "", label)
                screen, detail = screen_and_detail(label)
                if not screen or screen.lower().startswith("debug"):
                    continue
                name = f"{config}/{slug(screen)}.png"
                n = 2
                while name in seen:
                    name, n = f"{config}/{slug(screen)}-{n}.png", n + 1
                seen.add(name)
                os.makedirs(os.path.join(out, config), exist_ok=True)
                shutil.copy(os.path.join(export, a["exportedFileName"]), os.path.join(out, name))
                size = clean_png(os.path.join(out, name), orientation == "landscape")
                entry_out = {
                    "file": name,
                    "screen": screen,
                    "config": config,
                    "device": device,
                    "state": f"{appearance}, {orientation}",
                    "size": f"{size[0]}x{size[1]}",
                    "test": test,
                }
                if detail:
                    entry_out["detail"] = detail
                manifest.append(entry_out)
    if not manifest:
        sys.exit("No screenshots found")
    json.dump({"build": int(build), "commit": commit, "screenshots": manifest}, open(os.path.join(out, "manifest.json"), "w"), indent=1)
    configs = sorted({m["config"] for m in manifest})
    print(f"{len(manifest)} screenshots across {len(configs)} configs: {', '.join(configs)}")
    # Coverage: every config (each device in light and dark) and, per config, the screens every
    # config must have (build 121: duo-dark and three configs' Start Cooking were missing).
    expected = {f"{d}-{m}" for d in DEVICES for m in ("light", "dark")}
    problems = [f"no screenshots for {c}" for c in sorted(expected - set(configs))]
    screens = collections.defaultdict(set)
    for m in manifest:
        screens[m["config"]].add(re.sub(r" \((light|dark)\)$", "", m["screen"]))
    for c in configs:
        missing = missing_screens(c, screens[c])
        if missing:
            problems.append(f"{c} is missing: {', '.join(missing)}")
    if problems:
        print("\n".join(problems), file=sys.stderr)
        if os.environ.get("MISSING_OK") != "1":
            sys.exit("Screenshot coverage is incomplete (MISSING_OK=1 to publish anyway)")
    # Light and dark have the same shots: a difference means a decision in the harness turned on
    # a few points, and the review can't compare the pair. Never published.
    files = collections.defaultdict(set)
    for m in manifest:
        config, name = m["file"].split("/", 1)
        files[config].add(name)
    twins = twin_mismatches(files)
    if twins:
        print("\n".join(twins), file=sys.stderr)
        sys.exit("Light and dark screenshot sets differ: not publishing")
    # The same screen twice in one config (status bar and home indicator aside, under 1% changed)
    # is never published: build 122 passed four such pairs because the clock had moved on.
    try:
        import qa_shot_compare
    except ImportError as error:
        sys.exit(f"Can't check for duplicate screens ({error}): pip3 install pillow numpy")
    duplicates = [qa_shot_compare.describe(os.path.join(out, c), pair)
                  for c in configs for pair in qa_shot_compare.folder_duplicates(os.path.join(out, c))]
    if duplicates:
        print("\n".join(duplicates), file=sys.stderr)
        sys.exit(f"{len(duplicates)} pair(s) of screenshots show the same screen: not publishing")
    print("No duplicate screens")
    # The named exceptions, so the review sees each one (Hark's build 122 round 4 review, item 10).
    for name, pair in qa_shot_compare.ALLOWED_PAIRS.items():
        print(f"Allowed look-alikes, {name}: {' and '.join(sorted(pair))}")
    for c in configs:
        for screen, shot in shown_elsewhere(screens[c]):
            print(f"Not shot on {c}, {screen}: “{shot}” already shows it")
    for (config, screen), reason in sorted(COVERAGE_EXCEPTIONS.items()):
        if screen not in screens[config]:
            print(f"Not shot on {config}, {screen}: {reason}")
    archive = shutil.make_archive(out, "zip", out)
    print(f"Folder: {out}\nZip: {archive} ({os.path.getsize(archive) // 1_000_000} MB)")
    if os.environ.get("DRY_RUN") == "1":
        return

    tag = f"qa-screenshots-{build}-{int(time.time())}"
    run("gh", "release", "create", tag, archive, "--repo", REPO, "--draft",
        "--title", f"QA screenshots for build {build}, commit {commit[:7]} (temporary)",
        "--notes", "Temporary: the QA screenshots workflow publishes this as an artifact and deletes it.")
    started = time.time()
    # The run is dispatched on the build's own branch when it's pushed, so GitHub shows the
    # build's commit (Hark, Dec 1: a run on main read as the wrong build); main otherwise.
    branch = subprocess.run(["git", "rev-parse", "--abbrev-ref", "HEAD"], capture_output=True, text=True).stdout.strip()
    pushed = branch and subprocess.run(["git", "ls-remote", "--exit-code", "--heads", "origin", branch],
                                       capture_output=True).returncode == 0
    run("gh", "workflow", "run", "qa-screenshots.yml", "--repo", REPO, "--ref", branch if pushed else "main",
        "-f", f"build={build}", "-f", f"release={tag}")
    run_id = None
    for _ in range(30):
        time.sleep(5)
        runs = json.loads(run("gh", "run", "list", "--repo", REPO, "--workflow", "qa-screenshots.yml",
                              "--limit", "5", "--json", "databaseId,createdAt,displayTitle"))
        recent = [r for r in runs
                  if calendar.timegm(time.strptime(r["createdAt"], "%Y-%m-%dT%H:%M:%SZ")) >= started - 60]
        if recent:
            run_id = recent[0]["databaseId"]
            break
    if not run_id:
        sys.exit("The workflow run didn't start")
    subprocess.run(["gh", "run", "watch", str(run_id), "--repo", REPO, "--exit-status", "--interval", "15"],
                   stdout=subprocess.DEVNULL, check=True)
    artifacts = json.loads(run("gh", "api", f"repos/{REPO}/actions/runs/{run_id}/artifacts"))
    names = [a["name"] for a in artifacts.get("artifacts", [])]
    if f"qa-screenshots-{build}" not in names:
        sys.exit(f"Run {run_id} finished without the artifact")
    print(f"SCREENSHOTS READY build {build}, commit {commit[:7]}, run {run_id}")


if __name__ == "__main__":
    main()
