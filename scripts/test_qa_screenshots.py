"""Tests for qa-screenshots.py's failed-test gate."""
import importlib.util
import os
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("qa_screenshots", os.path.join(os.path.dirname(__file__), "qa-screenshots.py"))
qa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(qa)


class FailedTestsTest(unittest.TestCase):
    def folder(self, text):
        path = tempfile.mkdtemp()
        with open(os.path.join(path, "summary.txt"), "w") as f:
            f.write(text)
        return path

    def test_a_failure_blocks_the_set(self):
        run = self.folder("small-dark AppSweepQATests/SWEEP: FAILED (0 passed, 1 failed)\nlarge-dark ShopPrepQATests: ok (1 passed, 0 failed)\n")
        self.assertEqual(qa.failed_tests([run]), ["small-dark AppSweepQATests/SWEEP"])

    def test_a_passing_rerun_replaces_the_failure(self):
        run = self.folder("small-dark AppSweepQATests/SWEEP: FAILED (0 passed, 1 failed)\n")
        rerun = self.folder("small-dark AppSweepQATests/SWEEP: ok (1 passed, 0 failed)\n")
        self.assertEqual(qa.failed_tests([run, rerun]), [])

    def test_skips_and_notes_are_not_failures(self):
        run = self.folder("ipadP-dark ReviewAccountQATests: skipped (export REVIEW_ACCOUNT_EMAIL)\ndone in 1776s\n")
        self.assertEqual(qa.failed_tests([run]), [])



class WrongBuildTest(unittest.TestCase):
    def folder(self, number):
        path = tempfile.mkdtemp()
        if number is not None:
            with open(os.path.join(path, "build-number"), "w") as f:
                f.write(number + "\n")
        return path

    def test_runs_built_as_the_number_pass(self):
        self.assertEqual(qa.wrong_build("121", [self.folder("121"), self.folder("121")]), [])

    def test_another_number_or_none_blocks_the_set(self):
        other, none = self.folder("120"), self.folder(None)
        wrong = qa.wrong_build("121", [self.folder("121"), other, none])
        self.assertEqual(wrong, [f"{other}: built as 120", f"{none}: built as none"])


class SourceCommitTest(unittest.TestCase):
    """The set names the one commit its app was built from (Hark's qa/124 review, item 1)."""

    def folder(self, commit):
        path = tempfile.mkdtemp()
        if commit is not None:
            with open(os.path.join(path, "source-commit"), "w") as f:
                f.write(commit + "\n")
        return path

    def test_runs_from_one_commit_name_it(self):
        self.assertEqual(qa.source_commit([self.folder("abc123"), self.folder("abc123")]), "abc123")

    def test_changes_not_committed_block_the_set(self):
        with self.assertRaises(SystemExit):
            qa.source_commit([self.folder("abc123"), self.folder("abc123+changes")])

    def test_no_commit_blocks_the_set(self):
        with self.assertRaises(SystemExit):
            qa.source_commit([self.folder(None)])

    def test_runs_from_different_commits_block_the_set(self):
        with self.assertRaises(SystemExit):
            qa.source_commit([self.folder("abc123"), self.folder("def456")])


class CoverageTest(unittest.TestCase):
    ROWS = ["Pantry › scrolled to Butter", "Shop › scrolled to Flour"]

    def test_every_config_needs_the_butter_and_flour_rows(self):
        # One identical set for every config (Hark's build 123 review, item 3): iPads included.
        for config in ("small-light", "duo-dark", "large-light", "ipadL-light", "ipadP-dark"):
            have = set(qa.REQUIRED) - set(self.ROWS)
            self.assertEqual(qa.missing_screens(config, have), self.ROWS)
            self.assertEqual(qa.missing_screens(config, set(qa.REQUIRED)), [])

    def test_every_config_needs_the_scrolled_steps_and_the_middle_of_the_typed_list(self):
        new = ["Start Cooking › Steps scrolled", "Cooking › typed by hand › middle of ingredients"]
        for config in ("small-light", "duo-dark", "large-light", "ipadL-light", "ipadP-dark"):
            self.assertEqual(qa.missing_screens(config, set(qa.REQUIRED) - set(new)), new)

    def test_every_config_needs_the_middle_of_the_typed_recipe_page_ingredients(self):
        new = ["Recipe page › typed by hand › Ingredients › middle"]
        for config in ("small-light", "duo-dark", "large-light", "ipadL-light", "ipadP-dark"):
            self.assertEqual(qa.missing_screens(config, set(qa.REQUIRED) - set(new)), new)

    def test_every_config_needs_the_middle_of_the_imported_cooking_list(self):
        # Hark's build 123 review, round 2, item 9: the typed recipe had one, the imported none.
        new = ["Cooking › imported › middle of ingredients", "Recipe page › imported › Ingredients › end",
               "Recipe page › imported › Ingredients › middle"]
        for config in ("small-light", "duo-dark", "large-light", "ipadL-light", "ipadP-dark"):
            self.assertEqual(qa.missing_screens(config, set(qa.REQUIRED) - set(new)), new)

    def test_every_config_needs_send_list_with_a_store_and_the_web_photo_screens(self):
        # Build 124 (Merrill and Hark): Send List near the top of Shop with a store too, and both
        # Google Images picker screens, in every config.
        new = ["Shop › Send List with a store", "Web Photos 01 Search results",
               "Web Photos 02 Recipe with the picked photo"]
        for config in ("small-light", "duo-dark", "large-light", "ipadL-light", "ipadP-dark"):
            self.assertEqual(qa.missing_screens(config, set(qa.REQUIRED) - set(new)), new)

    def test_the_web_photo_names_match_the_ui_test(self):
        root = os.path.join(os.path.dirname(__file__), "..", "ios", "DinnerOSUITests")
        picker = open(os.path.join(root, "GoogleImagesPickerQATests.swift")).read()
        for name in ("Web Photos 01 Search results", "Web Photos 02 Recipe with the picked photo"):
            self.assertIn(f'"{name}"', picker)
        component = open(os.path.join(root, "ShopComponentQATests.swift")).read()
        self.assertIn('"Shop › Send List with a store"', component)

    def test_the_freeze_card_shots_are_never_allowed_look_alikes(self):
        # Hark's build 123 review, round 10, item 7: a card shot that repeats the shot before it
        # is left out, not allowed as a look-alike.
        import qa_shot_compare
        for a, b in (("shop-freeze-card", "shop-freeze-card-order"),
                     ("shop-freeze-card-order", "shop-freeze-card-this-week-s-cost"),
                     ("shop-freeze-card", "shop-freeze-card-this-week-s-cost")):
            self.assertIsNone(qa_shot_compare.allowed_name(f"ipadP-light/{a}.png", f"ipadP-light/{b}.png"))
        self.assertNotIn("Freeze card with both cards in view", qa_shot_compare.ALLOWED_PAIRS)
        self.assertNotIn("Shop that fits, as it opens and at the order card", qa_shot_compare.ALLOWED_PAIRS)
        # On a landscape iPad the imported list's middle is where Start Cooking lands.
        self.assertEqual(qa_shot_compare.allowed_name("ipadL-light/cooking-imported-middle-of-ingredients.png",
                                                      "ipadL-light/start-cooking-ingredients-scrolled.png"),
                         "iPad imported list middle, from either way in")
        self.assertEqual(qa.slug("Shop › Freeze card › this week’s cost"), "shop-freeze-card-this-week-s-cost")

    def test_the_imported_list_that_fits_is_allowed(self):
        import qa_shot_compare
        self.assertEqual(
            qa_shot_compare.allowed_name("ipadP-light/recipe-page-imported-ingredients-middle.png",
                                         "ipadP-light/recipe-page-imported-ingredients-end.png"),
            "Imported ingredients that fit, middle and end")
        self.assertIsNone(qa_shot_compare.allowed_name("a/recipe-page-imported-ingredients-end.png",
                                                       "a/recipe-page-typed-by-hand-ingredients-end.png"))

    def test_no_device_has_a_set_of_its_own(self):
        self.assertFalse(hasattr(qa, "REQUIRED_ON"))
        self.assertEqual(qa.COVERAGE_EXCEPTIONS, {})

    def test_the_ipad_look_alikes_are_allowed(self):
        import qa_shot_compare
        # Butter and the flour are scrolled up in every config: never an allowed look-alike
        # (Hark's build 123 review, round 2, item 9).
        self.assertIsNone(qa_shot_compare.allowed_name("ipadL-light/pantry.png", "ipadL-light/pantry-scrolled-to-butter.png"))
        self.assertIsNone(qa_shot_compare.allowed_name("ipadP-dark/shop-scrolled-to-flour.png", "ipadP-dark/shop.png"))
        self.assertIsNone(qa_shot_compare.allowed_name("a/pantry.png", "a/shop-scrolled-to-flour.png"))
        # Each Salsa shot is about its own row, so the two must differ everywhere (Hark's build
        # 123 review: they were one picture on a large iPhone and an iPad).
        self.assertIsNone(
            qa_shot_compare.allowed_name("ipadL-dark/shop-salsa-for-burrito-bowls.png",
                                         "ipadL-dark/shop-salsa-just-for-chicken-tacos.png"))
        self.assertNotIn("Both meals' Salsa rows fit on the screen", qa_shot_compare.ALLOWED_PAIRS)
        self.assertEqual(qa.slug("Shop › Salsa for Burrito Bowls (light)".replace(" (light)", "")),
                         "shop-salsa-for-burrito-bowls")
        # The published file names are what the sweep's screenshot names slug to.
        self.assertEqual(qa.slug("Pantry › scrolled to Butter"), "pantry-scrolled-to-butter")
        self.assertEqual(qa.slug("Shop › scrolled to Flour"), "shop-scrolled-to-flour")

    def test_the_sweep_and_the_swift_list_match(self):
        root = os.path.join(os.path.dirname(__file__), "..", "ios", "DinnerOSUITests")
        sweep = open(os.path.join(root, "AppSweepQATests.swift")).read()
        self.assertIn('"Pantry": "Butter", "Shop": "All-Purpose Flour"', sweep)
        self.assertIn("› scrolled to", sweep)
        helpers = open(os.path.join(root, "QAHelpers.swift")).read()
        self.assertNotIn("pantry-scrolled-to-butter", helpers)
        self.assertNotIn("shop-scrolled-to-flour", helpers)
        self.assertNotIn('"shop-freeze-card-order", "shop-freeze-card-this-week-s-cost"', helpers)
        self.assertNotIn('"shop-freeze-card", "shop-freeze-card-order"', helpers)

    def test_every_config_needs_the_end_shots(self):
        # The end of Account in every config, even where Account fits on the screen (Hark's build
        # 121 round 2 review, item 2).
        end = "Face ID › Back from the background › end"
        for config in ("small-light", "duo-dark", "large-light", "ipadL-light", "ipadP-dark"):
            self.assertEqual(qa.missing_screens(config, set(qa.REQUIRED) - {end}), [end])

    def test_a_card_shot_is_left_out_only_where_an_earlier_shot_shows_it(self):
        # Hark's build 123 review, round 10, item 7: where Shop as it opens shows the order card
        # whole, there's no order shot; where that or the order shot shows the cost card whole,
        # no cost shot. Without the shot that stands in, each is missing.
        order, cost = "Shop › Freeze card › order", "Shop › Freeze card › this week’s cost"
        opened = "Shop › Freeze card"
        have = set(qa.REQUIRED) - {order, cost}
        self.assertEqual(qa.missing_screens("ipadP-light", have), [])
        self.assertEqual(qa.missing_screens("ipadP-light", have - {opened}), [opened, order, cost])
        self.assertEqual(qa.missing_screens("large-dark", set(qa.REQUIRED) - {cost}), [])
        self.assertEqual(qa.shown_elsewhere(have), [(order, opened), (cost, opened)])
        self.assertEqual(qa.shown_elsewhere(set(qa.REQUIRED) - {cost}), [(cost, order)])
        self.assertEqual(qa.shown_elsewhere(set(qa.REQUIRED)), [])
        # Only these may be left out this way.
        self.assertEqual(set(qa.SHOWN_IN), {order, cost, "Recipe page › starter (Shared Recipes) › Ingredients › end",
                                            "Household › Account › Join the Beta",
                                            "Household › Version"})

    def test_the_no_store_screens_are_required_everywhere(self):
        # NoStoreListQATests (Merrill, Nov 30): published, and none of its screens may be left out.
        self.assertIn("NoStoreListQATests", qa.TESTS)
        for screen in ("Shop › Send List with no store", "Send List", "Send List › Reminders is off",
                       "Menu › card › Add to List", "Recipe page › Added to the list",
                       "Add a Recipe › Copied link", "Write Your Own › Type Several"):
            self.assertIn(screen, qa.REQUIRED)
            self.assertNotIn(screen, qa.SHOWN_IN)
            self.assertEqual(qa.missing_screens("duo-dark", set(qa.REQUIRED) - {screen}), [screen])

    def test_the_leftover_screens_are_required_everywhere(self):
        # LeftoversQATests (Merrill, Nov 30): published, and none of its screens may be left out.
        self.assertIn("LeftoversQATests", qa.TESTS)
        for screen in ("Household › Leftovers",
                       "Household › Leftovers › one removed", "Shop › Leftovers",
                       "Put the Groceries Away › Keep what’s left?", "Pantry › Keep what’s left?",
                       "Pantry › item › Leftovers", "Made › Some is left"):
            self.assertIn(screen, qa.REQUIRED)
            self.assertNotIn(screen, qa.SHOWN_IN)
            self.assertEqual(qa.missing_screens("small-light", set(qa.REQUIRED) - {screen}), [screen])

    def test_the_hide_screens_are_required_everywhere(self):
        # SharedRecipeHideQATests (Merrill, Nov 30): published, and none of its screens may be left out.
        self.assertIn("SharedRecipeHideQATests", qa.TESTS)
        for screen in ("Shared Recipes › photo held back", "Shared Recipes › More › Hide", "Shared Recipes › Hidden",
                       "Shared Recipes › Report and Hide reasons", "Shared Recipes › Reported",
                       "Household › Hidden Recipes", "Household › Hidden Recipes › empty"):
            self.assertIn(screen, qa.REQUIRED)
            self.assertNotIn(screen, qa.SHOWN_IN)
            self.assertEqual(qa.missing_screens("ipadL-light", set(qa.REQUIRED) - {screen}), [screen])

    def test_join_the_beta_is_left_out_only_where_an_account_shot_shows_it(self):
        # VersionAndBetaQATests (Merrill, Nov 30): kept where it rests whole as Account opens or
        # scrolled up; left out where it only comes up at Account's end.
        beta, version = "Household › Account › Join the Beta", "Household › Version copied"
        self.assertIn(beta, qa.REQUIRED)
        self.assertIn(version, qa.REQUIRED)
        self.assertIn("VersionAndBetaQATests", qa.TESTS)
        have = set(qa.REQUIRED) - {beta}
        self.assertEqual(qa.missing_screens("small-light", have), [])
        self.assertEqual(qa.shown_elsewhere(have), [(beta, "Face ID › Back from the background › end")])
        end = "Face ID › Back from the background › end"
        self.assertEqual(qa.missing_screens("small-light", have - {end}), [end, beta])
        self.assertEqual(qa.missing_screens("small-light", set(qa.REQUIRED) - {version}), [version])

    def test_every_config_shows_the_version_line(self):
        # Hark's build 123 review, round 12: the SE had no shot with "Version 1.0.1 (123)". A
        # config needs "Household › Version", or the Household shot where Household fits.
        version = "Household › Version"
        self.assertIn(version, qa.REQUIRED)
        self.assertEqual(qa.missing_screens("small-light", set(qa.REQUIRED) - {version, "Household"}),
                         ["Household", version])
        self.assertEqual(qa.missing_screens("ipadL-dark", set(qa.REQUIRED) - {version}), [])
        self.assertEqual(qa.shown_elsewhere(set(qa.REQUIRED) - {version}), [(version, "Household")])
        sweep = open(os.path.join(os.path.dirname(__file__), "..", "ios", "DinnerOSUITests",
                                  "AppSweepQATests.swift")).read()
        self.assertIn('"Household › Version (\\(mode))"', sweep)

    def test_account_that_fits_may_match_its_end(self):
        import qa_shot_compare
        self.assertEqual(
            qa_shot_compare.allowed_name("large-light/face-id-back-from-the-background.png",
                                         "large-light/face-id-back-from-the-background-end.png"),
            "Account that fits on the screen")
        self.assertEqual(qa.slug("Face ID › Back from the background › end"), "face-id-back-from-the-background-end")
        helpers = open(os.path.join(os.path.dirname(__file__), "..", "ios", "DinnerOSUITests", "QAHelpers.swift")).read()
        self.assertIn('"Account that fits on the screen": [', helpers)
        self.assertIn('"face-id-back-from-the-background", "face-id-back-from-the-background-end",', helpers)


class TwinTest(unittest.TestCase):
    """Light and dark take the same shots (Hark's build 123 review, round 9, item 10)."""

    def test_the_same_sets_pass(self):
        files = {"ipadL-light": {"menu.png", "shop.png"}, "ipadL-dark": {"menu.png", "shop.png"},
                 "small-light": {"menu.png"}}
        self.assertEqual(qa.twin_mismatches(files), [])

    def test_a_shot_only_one_twin_has_fails(self):
        end = "recipe-page-starter-shared-recipes-ingredients-end.png"
        files = {"ipadL-light": {"menu.png", end}, "ipadL-dark": {"menu.png"},
                 "large-light": {"menu.png"}, "large-dark": {"menu.png", "shop.png"}}
        self.assertEqual(qa.twin_mismatches(files), [
            "ipadL-light has what ipadL-dark doesn't: " + end,
            "large-dark has what large-light doesn't: shop.png",
        ])

    def test_the_starter_end_is_left_out_only_beside_its_top_shot(self):
        # Hark's build 123 review, round 10, item 7: where the whole list fits under its heading,
        # the end would be the top shot again, so there's one shot, never an allowed look-alike.
        end = "Recipe page › starter (Shared Recipes) › Ingredients › end"
        top = "Recipe page › starter (Shared Recipes) › Ingredients"
        for config in ("ipadL-dark", "ipadL-light", "large-light", "ipadP-dark"):
            self.assertEqual(qa.missing_screens(config, set(qa.REQUIRED) - {end}), [end])
            self.assertEqual(qa.missing_screens(config, (set(qa.REQUIRED) - {end}) | {top}), [])
        import qa_shot_compare
        self.assertIsNone(
            qa_shot_compare.allowed_name("ipadP-dark/recipe-page-starter-shared-recipes-ingredients.png",
                                         "ipadP-dark/recipe-page-starter-shared-recipes-ingredients-end.png"))
        helpers = open(os.path.join(os.path.dirname(__file__), "..", "ios", "DinnerOSUITests", "QAHelpers.swift")).read()
        self.assertNotIn('"Starter ingredients that fit on the screen"', helpers)
        # The UI test never takes an end shot scrolled less than its top shot.
        screens = open(os.path.join(os.path.dirname(__file__), "..", "ios", "DinnerOSUITests", "ScreensQATests.swift")).read()
        self.assertIn("scrolled less than the top shot", screens)


class DetailTest(unittest.TestCase):
    SKIPPED = "Start Cooking › an ingredient skipped here and used later"

    def test_the_skipped_ingredient_is_named_and_the_file_name_holds(self):
        # Hark's build 123 review: the manifest says which ingredient the shot skips.
        screen, detail = qa.screen_and_detail(self.SKIPPED + " (Cilantro)")
        self.assertEqual((screen, detail), (self.SKIPPED, "Cilantro"))
        self.assertEqual(qa.slug(screen), "start-cooking-an-ingredient-skipped-here-and-used-later")
        self.assertEqual(qa.missing_screens("ipadL-light", {screen} | set(qa.REQUIRED)), [])

    def test_the_appearance_is_not_a_detail(self):
        self.assertEqual(qa.screen_and_detail("Shop › Sauce with every item had (dark)"),
                         ("Shop › Sauce with every item had", ""))
        self.assertEqual(qa.screen_and_detail("Menu"), ("Menu", ""))

    def test_the_test_names_the_skipped_ingredient(self):
        test = open(os.path.join(os.path.dirname(__file__), "..", "ios", "DinnerOSUITests",
                                 "StartCookingQATests.swift")).read()
        self.assertIn('shot: "' + self.SKIPPED + ' (\\(skipped))"', test)


if __name__ == "__main__":
    unittest.main()
