"""Prepare local-only Dart replay, preserving annotation roles and page gaps."""
import argparse
import gzip
import json
from pathlib import Path

from ml_workspace.datasets.study import load_study
from ml_workspace.research.body_context import load_notebook


def prepare(manifest, correction, destination):
    study = load_study(manifest)
    root, m = manifest.resolve().parent.parent, study.manifest
    corrected = json.loads(correction.read_text(encoding="utf-8"))
    audit = json.loads((correction.parent / "boundary-review.json").read_text(encoding="utf-8"))
    edges = {r["row_id"] for r in audit["cases"]}
    confirmed = [g for g in corrected["gestures"] if g["physical_gesture_denominator_eligible"]]
    replaced = {i for g in confirmed for i in g["source_row_ids"]}
    rows = {r["row_id"]: r for r in study.rows}
    pages = {}
    def add(note):
        for p in note["pages"]:
            pages[p["id"]] = p
    for g in m["body_groups"].values():
        add(load_notebook(root / g["source_archive"]["path"]))
    for name in ["managed_p1_b2_canonical_r3", "managed_p1_b3_annotation"]:
        add(load_notebook(root / m["artifacts"][name]["path"]))
    parent = root / m["artifacts"]["managed_supplementary_parent"]["path"]
    for a in m["annotation_sets"].values():
        if a["annotation_author_id"] != m["research_policy"]["primary_annotator_id"]:
            add(load_notebook(parent, a["original_annotation"]["notebook_id"]))

    context = json.load(gzip.open(root / m["artifacts"]["body_context"]["path"]))
    geometry = {}
    for k,p in context["pages"].items():
        page = pages[p["page_id"]]
        by_id = {o["id"]: o for o in page["objects"]}
        geometry[k] = {"width": page["width"], "height": page["height"],
                       "objects": [[s["source_index"], by_id[s["object_id"]]] for s in p["strokes"]]}
    def case(r, points, duration):
        binding = context["bindings"][r["row_id"]]
        return {"id":r["row_id"], "points":points, "ms":duration,
                "target":r["has_ink_targets"], "key":binding["page_key"],
                "prefix":binding["prefix_count"], "label":r["label"],
                "group":r["book_group"], "role":r.get("annotation_author_id") or "body",
                "touchesEdge":r["row_id"] in edges}
    cases = [case(r,r["points"],r["duration_ms"]) for k,r in rows.items() if k not in replaced]
    # Only exact source seams are continuous. A positive observed run is
    # evidence; rejecting all visible runs does not classify the missing path.
    for g in confirmed:
        runs = []
        for i,s in enumerate(g["segments"]):
            p, times = s["points_page"],s["samples6"]
            if i and g["joins"][i-1]["state"] == "exact_seam":
                # The source validator has checked the page-local transform
                # to 1e-9 and the original time/pressure seam to 1e-12.
                runs[-1][0].extend(p[1:])
                runs[-1][2] = times[-1][2]
            else:
                runs.append([list(p),times[0][2],times[-1][2],s["source_row_id"]])
        for i,(p,t0,t1,k) in enumerate(runs):
            r=case(rows[k],p,t1-t0)
            r.update(id=f'{g["gesture_id"]}:run{i+1}',gesture=g["gesture_id"])
            cases.append(r)
    with gzip.open(destination,"xt",encoding="utf-8") as f:
        json.dump({"pages":geometry,"cases":cases,"replacedRows":sorted(replaced)},
                  f,separators=(",",":"),allow_nan=False)
    print(len(cases),"observations;",len(confirmed),"confirmed clipped gestures")


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    for key in ["manifest","correction","output"]:
        parser.add_argument("--"+key,required=True,type=Path)
    args=parser.parse_args()
    prepare(args.manifest,args.correction,args.output)

