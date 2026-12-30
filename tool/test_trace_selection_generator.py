"""Regression for deferred proposals in read-only scope instrumentation."""
from pathlib import Path
import tempfile
import unittest

from ml_workspace.research.trace_selection_generator import generate, wrap_proposals
from ml_workspace.research.range_call_gate_probe import stage


class SelectionTraceTests(unittest.TestCase):
    def test_pending_proposal_keeps_its_destination(self):
        source = "pendingClippedCompletion.addAll(learnedWholeProposals(trace, removed, clippedNonVerticalOnly: true));"
        actual, hooks = wrap_proposals(source, ['learnedWholeProposals'])
        self.assertEqual(hooks, ['learnedWholeProposals'])
        self.assertIn("destination: 'pendingClippedCompletion'", actual)
        self.assertIn('clippedNonVerticalOnly: true)', actual)

    def test_diagnostics_are_only_captured_during_offline_replay(self):
        root = Path(__file__).resolve().parents[1]
        core = root / 'lib/core'
        scratch = root / 'build/tool-temp/selection-trace-generator'
        scratch.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as temporary:
            output = Path(temporary) / 'probe'
            stage(core, output)
            runtime = (core / 'scribble_eraser.dart').read_text(encoding='utf-8')
            probe = (output / 'traced_eraser.dart').read_text(encoding='utf-8')
            for marker in ('diagnosticRows', 'body_ownership_rejection',
                           'initial_feature_gate', 'member_budget', 'learned_budget'):
                self.assertNotIn(marker, runtime)
                self.assertIn(marker, probe)
            self.assertEqual(probe.count("researchProposal('learnedWholeProposals'"), 2)
            self.assertEqual(probe.count("researchProposal('_completeRowBoundaryStrokes'"), 1)

    def test_final_selection_is_recorded_after_pending_commit(self):
        root = Path(__file__).resolve().parents[1]
        scratch = root / 'build/tool-temp/selection-trace-generator'
        scratch.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as temporary:
            output = Path(temporary) / 'generated'
            generate(root / 'lib/core', output)
            main = (output / 'traced_eraser.dart').read_text(encoding='utf-8')
            commit = main.index('removed.addAll(pendingClippedCompletion);')
            snapshot = main.index("researchSnapshot('final_result'")
            self.assertLess(commit, snapshot)
            self.assertIn('clipped.difference(removed)', main[snapshot:snapshot + 100])
            helper = output / 'scribble_range/pass_envelope.dart'
            self.assertTrue(helper.exists())
            self.assertIn("part of '../traced_eraser.dart';", helper.read_text(encoding='utf-8'))
            self.assertIn('_adjacentPassEnvelopes', helper.read_text(encoding='utf-8'))
            bounded = output / 'scribble_range/bounded_return.dart'
            self.assertIn("part of '../traced_eraser.dart';", bounded.read_text(encoding='utf-8'))
            self.assertIn("researchProposal('_completeBoundedBodyReturns'", main)
            completion = main.index("researchProposal('_completeBoundedBodyReturns'")
            self.assertLess(commit, completion)
            self.assertLess(completion, snapshot)


if __name__ == '__main__':
    unittest.main()
