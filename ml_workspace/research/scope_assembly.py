"""Evidence-preserving weak purple-scope grouping; never creates target truth."""
from collections import Counter, defaultdict
import math
import numpy as np

STYLE_FIELDS = ('color','brush','strokeWidth','opacity','rotation','scaleX','scaleY',
                'pressureEnabled','speedEnabled','tiltEnabled','tiltShading','smoothing')
SAME_PAGE_GAP_MS = 50.0
SAME_PAGE_DISTANCE = 2.0
CROSS_PAGE_GAP_MS = 1000.0
CROSS_PAGE_DISTANCE = 80.0
EDGE_TOLERANCE = 2.0
PRESSURE_TOLERANCE = .2
CLOSED_SCOPE_RATIO = .35
PARTIAL_SCOPE_RATIO = .6


def _style(record):
    return tuple(record['raw_object'].get(k) for k in STYLE_FIELDS)


def _interval(record):
    points = np.asarray(record['raw_object']['points'],float)
    if points.ndim!=2 or len(points)<2 or points.shape[1]<4 or not np.isfinite(points[:,:4]).all():
        return None
    if np.any(np.diff(points[:,2])<0) or points[-1,2]<=points[0,2]:
        return None
    return float(points[0,2]),float(points[-1,2])


def assemble_note(note):
    records = [a for a in note['annotations'] if a['kind']=='purple']
    by_key = {r['source_key']:r for r in records}
    if len(by_key)!=len(records):
        raise ValueError('Purple source keys must be unique')
    pages = {p['page_id']:p for p in note['pages']}
    intervals = {r['source_key']:_interval(r) for r in records}
    flags = {r['source_key']:[] for r in records}
    candidates = []
    usable = [r for r in records if intervals[r['source_key']] is not None and len(r['points_doc'])>1]
    for r in records:
        if intervals[r['source_key']] is None:
            flags[r['source_key']].append('no_positive_monotonic_time_interval')

    def add(before,after,kind,limit_time,limit_distance):
        first,last = intervals[before['source_key']],intervals[after['source_key']]
        gap = last[0]-first[1]
        distance = float(np.linalg.norm(np.asarray(before['points_doc'][-1])-after['points_doc'][0]))
        if not 0<=gap<=limit_time or distance>limit_distance or _style(before)!=_style(after):
            return
        pressure = abs(before['raw_object']['points'][-1][3]-after['raw_object']['points'][0][3])
        if kind=='cross_page_gap' and pressure>PRESSURE_TOLERANCE and not math.isclose(pressure,PRESSURE_TOLERANCE,rel_tol=0,abs_tol=1e-12):
            return
        candidates.append({'from':before['source_key'],'to':after['source_key'],'kind':kind,
                           'time_gap_ms':gap,'endpoint_distance':distance,'pressure_delta':pressure,
                           'evidence':'geometric_and_time_candidate_not_physical_input_proof'})

    groups = defaultdict(list)
    for r in records:
        groups[r['page_id']].append(r)
    for group in groups.values():
        def start_time(r):
            points = r['raw_object']['points']
            return points[0][2] if points and len(points[0])>2 and math.isfinite(points[0][2]) else math.inf
        ordered = sorted(group,key=lambda r:(start_time(r),r['source_key']))
        for before,after in zip(ordered,ordered[1:]):
            if intervals[before['source_key']] is not None and intervals[after['source_key']] is not None:
                add(before,after,'same_page_seam',SAME_PAGE_GAP_MS,SAME_PAGE_DISTANCE)
    ordered = sorted(usable,key=lambda r:(intervals[r['source_key']][0],r['source_key']))
    for i,before in enumerate(ordered):
        before_page = pages[before['page_id']]
        for after in ordered[i+1:]:
            if intervals[after['source_key']][0]-intervals[before['source_key']][1]>CROSS_PAGE_GAP_MS:
                break
            after_page = pages[after['page_id']]
            step = after['page_index']-before['page_index']
            if abs(step)!=1:
                continue
            end_y,start_y = before['points_page'][-1][1],after['points_page'][0][1]
            facing = ((step==1 and abs(end_y-before_page['height'])<=EDGE_TOLERANCE and abs(start_y)<=EDGE_TOLERANCE)
                      or (step==-1 and abs(end_y)<=EDGE_TOLERANCE and abs(start_y-after_page['height'])<=EDGE_TOLERANCE))
            if facing:
                add(before,after,'cross_page_gap',CROSS_PAGE_GAP_MS,CROSS_PAGE_DISTANCE)

    incoming,outgoing = Counter(c['to'] for c in candidates),Counter(c['from'] for c in candidates)
    neighbors = defaultdict(set)
    for edge in candidates:
        neighbors[edge['from']].add(edge['to']);neighbors[edge['to']].add(edge['from'])
    ambiguous = {k for k in by_key if incoming[k]>1 or outgoing[k]>1}
    frontier = list(ambiguous)
    while frontier:
        key = frontier.pop()
        for neighbor in neighbors[key]-ambiguous:
            ambiguous.add(neighbor);frontier.append(neighbor)
    for key in ambiguous:
        flags[key].append('ambiguous_link_component_not_joined')
    accepted = [e for e in candidates if e['from'] not in ambiguous and e['to'] not in ambiguous]
    successor = {e['from']:e for e in accepted}
    predecessors = {e['to'] for e in accepted}
    chains,seen = [],set()
    starts = sorted(set(by_key)-predecessors,key=lambda k:(intervals[k][0] if intervals[k] else math.inf,k))
    for start in starts:
        chain,links = [start],[]
        while chain[-1] in successor:
            edge = successor[chain[-1]]
            if edge['to'] in chain:
                raise ValueError('Purple link cycle must not be closed into a scope')
            links.append(edge);chain.append(edge['to'])
        chains.append((chain,links));seen.update(chain)
    if seen!=set(by_key):
        raise ValueError('Every purple source object must occur in exactly one scope')
    scopes = []
    for keys,links in chains:
        points = [p for key in keys for p in by_key[key]['points_doc']]
        combined_flags = sorted({flag for key in keys for flag in flags[key]})
        if points:
            p = np.asarray(points,float)
            diagonal = float(np.linalg.norm(np.ptp(p,axis=0)))
            close_gap = float(np.linalg.norm(p[-1]-p[0]))
            ratio = close_gap/diagonal if diagonal else None
        else:
            diagonal,close_gap,ratio = 0.0,None,None
        state = 'closed' if ratio is not None and ratio<=CLOSED_SCOPE_RATIO else 'partial' if ratio is not None and ratio<=PARTIAL_SCOPE_RATIO else 'uncertain'
        scopes.append({'scope_id':'scope:'+keys[0],'annotation_set_id':note['annotation_set_id'],
                       'annotation_author_id':note['annotation_author_id'],'body_group':note['body_group'],
                       'source_keys':keys,'source_object_count':len(keys),'page_indexes':sorted({by_key[k]['page_index'] for k in keys}),
                       'points_doc':points,'connectors':links,'close_gap':close_gap,'closure_ratio':ratio,
                       'bbox_diagonal':diagonal,'geometry_state':state,'flags':combined_flags,
                       'scope_truth':'weak_pending_review','physical_input_count_confirmed':False})
    return {'scopes':scopes,'candidate_links':candidates,'accepted_links':accepted,
            'purple_source_count':len(records),'scope_count':len(scopes)}
