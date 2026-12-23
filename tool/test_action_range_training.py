import unittest

from ml_workspace.training.train_action_range import scoring_gate


class ScoringGateTest(unittest.TestCase):
    def trace(self, entries=1, memberships=1):
        return [dict(stage='before_rows', entries=[{}] * entries),
                dict(stage='row', members=['member'] * memberships),
                dict(stage='row_end', row_failed=False, row_budget=False,
                     split_budget=False, glyph_budget=False)]

    def test_missing_or_duplicate_completion(self):
        trace = self.trace()
        self.assertFalse(scoring_gate(trace[:-1]))
        self.assertFalse(scoring_gate(trace + [trace[-1]]))
        self.assertTrue(scoring_gate(trace))

    def test_all_failure_gates(self):
        for key in ('row_failed', 'row_budget', 'split_budget', 'glyph_budget'):
            with self.subTest(key=key):
                trace = self.trace()
                trace[-1][key] = True
                self.assertFalse(scoring_gate(trace))

    def test_work_limits(self):
        self.assertTrue(scoring_gate(self.trace(256, 256)))
        self.assertFalse(scoring_gate(self.trace(257, 1)))
        self.assertFalse(scoring_gate(self.trace(1, 257)))


if __name__ == '__main__':
    unittest.main()
