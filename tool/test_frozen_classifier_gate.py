import json
from pathlib import Path
import tempfile
import unittest

from ml_workspace.research.frozen_acceptance import source_contract, verify, verify_classifier


class FrozenClassifierGateTest(unittest.TestCase):
    def test_geometry_part_requires_its_own_exact_validated_pin(self):
        parent = Path('build/tool-temp/frozen-classifier-gate')
        parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=parent) as directory:
            root = Path(directory).resolve()
            geometry_path = root / 'lib/core/scribble_range/member_geometry.dart'
            part_path = geometry_path.with_name('content_partition.dart')
            geometry_path.parent.mkdir(parents=True)
            (root / 'assets/models').mkdir(parents=True)
            (root / 'lib/core/scribble.dart').write_text(
                "import 'scribble_range/member_geometry.dart';\nimport 'ink_smoothing.dart';\n", encoding='utf-8')
            preview_path = root / 'lib/core/ink_smoothing.dart'
            preview_path.write_text('// original preview\n', encoding='utf-8')
            (root / 'lib/core/scribble_eraser.dart').write_text('// executor\n', encoding='utf-8')
            geometry_path.write_text("part 'content_partition.dart';\n// original\n", encoding='utf-8')
            part_path.write_text("part of 'member_geometry.dart';\n// original part\n", encoding='utf-8')
            (root / 'assets/models/scribble_intent_v2.json').write_text(
                json.dumps({'fixed': True}), encoding='utf-8')
            checkpoint = dict(schema='dongran.frozen-acceptance.v1', model={'fixed': True},
                              source_contract=source_contract(root))
            geometry = "part 'content_partition.dart';\n// validated library\n"
            part = "part of 'member_geometry.dart';\n// validated part\n"
            geometry_path.write_text(geometry, encoding='utf-8')
            part_path.write_text(part, encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'Classifier inference changed'):
                verify_classifier(checkpoint, root, approved_geometry_source=geometry)
            with self.assertRaisesRegex(ValueError, 'requires its library source pin'):
                verify_classifier(checkpoint, root, approved_partition_source=part)
            receipt = verify_classifier(checkpoint, root, approved_geometry_source=geometry,
                                        approved_partition_source=part)
            self.assertTrue(receipt['approved_partition_source_matches'])
            self.assertEqual(set(receipt['inference_source_changes']), {
                'lib/core/scribble_range/member_geometry.dart',
                'lib/core/scribble_range/content_partition.dart',
            })
            preview = '// previously validated live preview\n'
            preview_path.write_text(preview, encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'Classifier inference changed'):
                verify_classifier(checkpoint, root, approved_geometry_source=geometry,
                                  approved_partition_source=part)
            receipt = verify_classifier(checkpoint, root, approved_geometry_source=geometry,
                                        approved_partition_source=part, approved_preview_source=preview)
            self.assertTrue(receipt['approved_preview_source_matches'])
            self.assertTrue(receipt['classifier_source_except_approved_sources_unchanged'])
            self.assertFalse(receipt['classifier_source_except_approved_geometry_unchanged'])
            preview_path.write_text('// later unapproved preview\n', encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'Approved live-preview source changed'):
                verify_classifier(checkpoint, root, approved_geometry_source=geometry,
                                  approved_partition_source=part, approved_preview_source=preview)
            preview_path.write_text('// original preview\n', encoding='utf-8')
            part_path.write_text('// later unapproved edit\n', encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'Approved geometry part changed'):
                verify_classifier(checkpoint, root, approved_geometry_source=geometry,
                                  approved_partition_source=part)

    def test_pinned_geometry_exception_does_not_allow_other_inference_changes(self):
        parent = Path('build/tool-temp/frozen-classifier-gate')
        parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=parent) as directory:
            root = Path(directory).resolve()
            (root / 'lib/core/scribble_range').mkdir(parents=True)
            (root / 'assets/models').mkdir(parents=True)
            for name, value in {
                'lib/core/scribble.dart': "import 'scribble_range/member_geometry.dart';\nimport 'classifier_part.dart';\n",
                'lib/core/classifier_part.dart': '// unchanged inference\n',
                'lib/core/scribble_range/member_geometry.dart': '// original geometry\n',
                'lib/core/scribble_eraser.dart': '// original executor\n',
                'assets/models/scribble_intent_v2.json': json.dumps({'fixed': True}),
            }.items():
                (root / name).write_text(value, encoding='utf-8')
            checkpoint = dict(schema='dongran.frozen-acceptance.v1', model={'fixed': True},
                              source_contract=source_contract(root))
            geometry = root / 'lib/core/scribble_range/member_geometry.dart'
            candidate = '// authorized numerically equivalent geometry\n'
            geometry.write_text(candidate, encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'Classifier inference changed'):
                verify_classifier(checkpoint, root)
            receipt = verify_classifier(checkpoint, root, approved_geometry_source=candidate)
            self.assertFalse(receipt['classifier_source_unchanged'])
            self.assertTrue(receipt['classifier_source_except_approved_geometry_unchanged'])
            (root / 'lib/core/classifier_part.dart').write_text('// unintended change\n', encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'Classifier inference changed'):
                verify_classifier(checkpoint, root, approved_geometry_source=candidate)
            geometry.write_text('// changed after validation\n', encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'Approved geometry source changed'):
                verify_classifier(checkpoint, root, approved_geometry_source=candidate)

    def test_executor_repair_does_not_weaken_the_original_freeze(self):
        parent = Path('build/tool-temp/frozen-classifier-gate')
        parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=parent) as directory:
            root = Path(directory).resolve()
            (root / 'lib/core').mkdir(parents=True)
            (root / 'assets/models').mkdir(parents=True)
            for name, value in {
                'lib/core/scribble.dart': "import 'classifier_part.dart';\n",
                'lib/core/classifier_part.dart': '// fixed inference\n',
                'lib/core/scribble_eraser.dart': '// original executor\n',
                'assets/models/scribble_intent_v2.json': json.dumps({'fixed': True}),
            }.items():
                (root / name).write_text(value, encoding='utf-8')
            checkpoint = dict(schema='dongran.frozen-acceptance.v1', model={'fixed': True},
                              source_contract=source_contract(root))
            verify(checkpoint, root)
            executor = root / 'lib/core/scribble_eraser.dart'
            executor.write_text('// authorized repair\n', encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'executor source changed'):
                verify(checkpoint, root)
            receipt = verify_classifier(checkpoint, root)
            self.assertTrue(receipt['classifier_source_unchanged'])
            self.assertEqual(receipt['executor_source_changes'], ['lib/core/scribble_eraser.dart'])
            part = root / 'lib/core/classifier_part.dart'
            part.write_text('// unintended classifier change\n', encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'Classifier inference changed'):
                verify_classifier(checkpoint, root)


if __name__ == '__main__':
    unittest.main()
