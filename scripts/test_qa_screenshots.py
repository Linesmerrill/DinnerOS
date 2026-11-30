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

    def test_the_freeze_card_shots_that_fit_together_are_allowed(self):
        import qa_shot_compare
        self.assertEqual(
            qa_shot_compare.allowed_name("ipadP-light/shop-freeze-card-order.png",
                                         "ipadP-light/shop-freeze-card-this-week-s-cost.png"),
            "Freeze card with both cards in view")
        # Where all of Shop fits as it opens (the upright iPad), the order shot is that screen.
        self.assertEqual(qa_shot_compare.allowed_name("ipadP-light/shop-freeze-card.png",
                                                      "ipadP-light/shop-freeze-card-order.png"),
                         "Shop that fits, as it opens and at the order card")
        # The cost shot is still a screen of its own.
        self.assertIsNone(qa_shot_compare.allowed_name("ipadP-light/shop-freeze-card.png",
                                                       "ipadP-light/shop-freeze-card-this-week-s-cost.png"))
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
        self.assertIn('"shop-freeze-card-order", "shop-freeze-card-this-week-s-cost"', helpers)

    def test_every_config_needs_the_end_shots(self):
        # The end of Account and the freeze card's two cards, in every config: no exceptions,
        # even where Account fits on the screen (Hark's build 121 round 2 review, item 2).
        ends = ["Face ID › Back from the background › end", "Shop › Freeze card › order",
                "Shop › Freeze card › this week’s cost"]
        for config in ("small-light", "duo-dark", "large-light", "ipadL-light", "ipadP-dark"):
            have = set(qa.REQUIRED) - set(ends)
            self.assertEqual(qa.missing_screens(config, have), ends)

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

    def test_the_starter_end_is_required_everywhere(self):
        end = "Recipe page › starter (Shared Recipes) › Ingredients › end"
        for config in ("ipadL-dark", "ipadL-light", "large-light", "ipadP-dark"):
            self.assertEqual(qa.missing_screens(config, set(qa.REQUIRED) - {end}), [end])
        import qa_shot_compare
        self.assertEqual(
            qa_shot_compare.allowed_name("ipadP-dark/recipe-page-starter-shared-recipes-ingredients.png",
                                         "ipadP-dark/recipe-page-starter-shared-recipes-ingredients-end.png"),
            "Starter ingredients that fit on the screen")
        helpers = open(os.path.join(os.path.dirname(__file__), "..", "ios", "DinnerOSUITests", "QAHelpers.swift")).read()
        self.assertIn('"Starter ingredients that fit on the screen": [', helpers)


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
