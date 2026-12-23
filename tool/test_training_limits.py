"""Keep offline exports aligned with the shipped geometric gates."""
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("notes_training", ROOT / "ml_workspace/training/train.py")
training = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(training)
MODES = ("conservative", "standard", "sensitive")


def high_confidence_model(**overrides):
    model = dict(weights=[0] * 7, means=[0] * 7, scales=[1] * 7, bias=20,
                 limits=training.LIMITS, threshold=.99)
    model.update(overrides)
    return model


def features(reversals, path_ratio=5.0, revisit=.8, straightness=0.0, extent=100.0, duration=1000.0):
    return [reversals, path_ratio, revisit, straightness, 8.0, extent, duration]


class TrainingLimitsTests(unittest.TestCase):
    def test_identical_short_and_long_paths_share_eligibility_in_every_mode(self):
        paths = [([(0 if i % 2 == 0 else 100, i * 2.0) for i in range(15)], True),
                 ([(i, i) for i in range(100)], False)]
        self.assertNotIn("max_duration_ms", training.LIMITS)
        for mode in MODES:
            for points, expected in paths:
                short = training.extract(points, 500)
                self.assertEqual(training.eligible(short, training.LIMITS, mode), expected)
                for duration in (0, 7000, 7001, 60000, 3600000):
                    with self.subTest(mode=mode, duration=duration, expected=expected):
                        long = training.extract(points, duration)
                        self.assertEqual(long[:-1], short[:-1])
                        self.assertEqual(long[-1], duration)
                        self.assertEqual(training.eligible(long, training.LIMITS, mode), expected)

    def test_invalid_durations_still_fail_feature_extraction(self):
        points = [(0 if i % 2 == 0 else 100, i * 2.0) for i in range(15)]
        for duration in (-1, float("nan"), float("inf")):
            self.assertIsNone(training.extract(points, duration))

    def test_export_uses_current_shipped_limits(self):
        shipped = json.loads((ROOT / "assets/models/model_config.json").read_text(encoding="utf-8"))
        self.assertEqual(training.LIMITS, shipped["limits"])
        rows = [
            {"label": 0, "features": [1, 2, .2, .5, 1, 20, 100]},
            {"label": 1, "features": [7, 7, .8, .1, 8, 100, 900]},
        ]
        self.assertEqual(training.fit(rows, epochs=1)["limits"], shipped["limits"])

    def test_evaluation_uses_the_evaluated_models_own_limits(self):
        model = dict(weights=[0] * 7, means=[0] * 7, scales=[1] * 7, bias=20,
                     limits={**training.LIMITS, "min_reversals": 100})
        result = training.evaluate(model, [
            {"label": 1, "features": [6, 6, .8, .1, 9, 50, 500]},
            {"label": 0, "features": [1, 2, .1, .5, 2, 30, 300]},
        ], .99)
        self.assertEqual(result["tp"], 0)
        self.assertEqual(result["fn"], 1)


class SensitivityModeTests(unittest.TestCase):
    def setUp(self):
        self.model = high_confidence_model()

    def evaluate(self, rows, mode):
        return training.evaluate(self.model, rows, .99, mode=mode)

    def test_negative_with_four_reversals_passes_standard_but_not_conservative(self):
        rows = [{"label": 0, "features": features(4)},
                {"label": 1, "features": features(5)}]
        self.assertEqual(self.evaluate(rows, "conservative")["fp"], 0)
        self.assertEqual(self.evaluate(rows, "standard")["fp"], 1)
        self.assertEqual(self.evaluate(rows, "sensitive")["fp"], 1)
        self.assertEqual(self.evaluate(rows, "standard")["tn"], 0)

    def test_negative_with_three_reversals_only_reaches_sensitive(self):
        rows = [{"label": 0, "features": features(3)},
                {"label": 1, "features": features(5)}]
        self.assertEqual(self.evaluate(rows, "conservative")["fp"], 0)
        self.assertEqual(self.evaluate(rows, "standard")["fp"], 0)
        self.assertEqual(self.evaluate(rows, "sensitive")["fp"], 1)

    def test_positive_with_five_reversals_satisfies_conservative(self):
        rows = [{"label": 1, "features": features(5)},
                {"label": 0, "features": features(1)}]
        for mode in MODES:
            self.assertEqual(self.evaluate(rows, mode)["tp"], 1, mode)

    def test_all_modes_share_the_density_floor(self):
        rows = [{"label": 0, "features": features(8, path_ratio=training.LIMITS["min_path_ratio"] - .1)},
                {"label": 1, "features": features(5)}]
        for mode in MODES:
            metrics = self.evaluate(rows, mode)
            self.assertEqual((metrics["fp"], metrics["tn"]), (0, 1), mode)

    def test_default_mode_is_standard(self):
        rows = [{"label": 0, "features": features(4)},
                {"label": 1, "features": features(5)}]
        self.assertEqual(training.evaluate(self.model, rows, .99),
                         training.evaluate(self.model, rows, .99, mode="standard"))
        self.assertEqual(set(training.evaluate_modes(self.model, rows, .99)), set(MODES))

    def test_conservative_only_gate_misses_a_standard_false_positive(self):
        rows = [{"label": 0, "features": features(4)},
                {"label": 1, "features": features(5)}]
        conservative = self.evaluate(rows, "conservative")
        modes = training.evaluate_modes(self.model, rows, .99)
        self.assertLessEqual(conservative["false_positive_rate"], .001)
        self.assertGreater(modes["standard"]["false_positive_rate"], .001)
        self.assertFalse(all(m["false_positive_rate"] <= .001 for m in modes.values()))

    def test_threshold_floor_follows_the_mode(self):
        model = high_confidence_model(bias=2.75)  # sigmoid(2.75) is about .94
        rows = [{"label": 1, "features": features(5)},
                {"label": 0, "features": features(1)}]
        self.assertEqual(training.evaluate(model, rows, .92, mode="sensitive")["tp"], 1)
        self.assertEqual(training.evaluate(model, rows, .95, mode="standard")["tp"], 0)
        self.assertEqual(training.evaluate(model, rows, .95, mode="conservative")["tp"], 0)


class PromoteGateTests(unittest.TestCase):
    PROMOTE = ROOT / "ml_workspace/evaluation/promote.py"

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)

    @staticmethod
    def metrics(mode):
        return dict(tp=100, fp=0, tn=4000, fn=0, precision=1.0, recall=1.0,
                    false_positive_rate=0.0, negative_count=4000, positive_count=100,
                    fpr_upper_bound_95=3 / 4000, mode=mode, threshold=.98)

    def report(self):
        return dict(dataset_sha256="a" * 64, seed=173, source="real", threshold=.98,
                    default_mode="standard", evaluated_modes=list(MODES), target_fpr=.001,
                    evaluated_limits=dict(training.LIMITS),
                    validation=self.metrics("standard"), test=self.metrics("standard"),
                    validation_modes={mode: self.metrics(mode) for mode in MODES},
                    test_modes={mode: self.metrics(mode) for mode in MODES},
                    production_eligible=True)

    @staticmethod
    def model():
        return dict(threshold=.98, limits=dict(training.LIMITS),
                    validation=dict(dataset_sha256="a" * 64))

    def run_promote(self, report, model):
        run = Path(tempfile.mkdtemp(dir=self.tmp.name))
        destination = run / "promoted.json"
        (run / "evaluation.json").write_text(json.dumps(report))
        (run / "model_config.json").write_text(json.dumps(model))
        result = subprocess.run(
            [sys.executable, str(self.PROMOTE), str(run), "--destination", str(destination)],
            capture_output=True, text=True)
        return result, destination

    def test_promote_accepts_a_three_mode_report(self):
        result, destination = self.run_promote(self.report(), self.model())
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(destination.exists())

    def test_promote_rejects_a_conservative_only_report(self):
        report = self.report()
        for key in ("default_mode", "evaluated_modes", "validation_modes", "test_modes"):
            del report[key]
        result, _ = self.run_promote(report, self.model())
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("sensitivity modes", result.stderr)

    def test_promote_rejects_any_failing_mode(self):
        report = self.report()
        report["test_modes"]["sensitive"]["false_positive_rate"] = .01
        result, _ = self.run_promote(report, self.model())
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("test sensitive", result.stderr)

    def test_promote_rejects_evaluated_limits_that_differ_from_the_model(self):
        report = self.report()
        report["evaluated_limits"] = dict(training.LIMITS, min_reversals=9)
        result, _ = self.run_promote(report, self.model())
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("limits", result.stderr)

    def test_promote_rejects_synthetic_reports(self):
        report = self.report()
        report["source"] = "synthetic_smoke_only"
        result, _ = self.run_promote(report, self.model())
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("human participant-disjoint", result.stderr)


if __name__ == "__main__":
    unittest.main()
