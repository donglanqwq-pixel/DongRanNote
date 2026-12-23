"""Coordinate-only progression vs long-lag repeated-sweep research descriptors."""
import math
import numpy as np
from ml_workspace.research.body_contacts import prepare_body

FEATURE_NAMES = [
    'long_lag_parallel_overlap_25', 'long_lag_parallel_overlap_40',
    'quarter_centroid_dispersion', 'quarter_centroid_path',
    'mean_quarter_diameter', 'quarter_centroid_progress',
]


def extract_temporal(points):
    try:
        sampled = prepare_body(points).points
    except ValueError:
        return None
    if len(sampled) < 2:
        return None
    diameter = float(np.sqrt(np.max(((sampled[:, None]-sampled[None, :])**2).sum(axis=2))))
    raw_span = float(np.linalg.norm(np.ptp(np.asarray(points, float), axis=0)))
    if not np.isfinite(diameter) or diameter <= 1e-10*raw_span:
        return None
    p = (sampled-sampled[0])/diameter
    v = np.diff(p, axis=0)
    lengths = np.linalg.norm(v, axis=1)
    if not lengths.sum():
        return None
    active = lengths > 0
    tangent = np.zeros_like(v)
    tangent[active] = v[active]/lengths[active,None]
    fractions = np.array([.1,.3,.5,.7,.9])
    probes = (p[:-1,None,:]+v[:,None,:]*fractions[None,:,None]).reshape(-1,2)
    weights = np.repeat(lengths/5,5)/lengths.sum()
    times = np.linspace(0,1,len(p))
    probe_times = (times[:-1,None]+np.diff(times)[:,None]*fractions[None,:]).reshape(-1)
    current = np.repeat(np.arange(len(v)),5)
    earlier = np.arange(len(v))
    delta = probes[:,None,:]-p[None,:-1,:]
    squares = np.where(active,lengths**2,1)
    geometric_t = np.clip((delta*v[None,:,:]).sum(axis=2)/squares,0,1)
    parallel = np.abs(tangent[current]@tangent.T) >= math.cos(math.radians(20))
    values = []
    for lag in (.25,.40):
        cutoff = probe_times[:,None]-lag
        maximum = np.clip((cutoff-times[None,:-1])/np.diff(times),0,1)
        t = np.minimum(geometric_t,maximum)
        distance_sq = ((delta-t[...,None]*v[None,:,:])**2).sum(axis=2)
        allowed = ((times[None,:-1] < cutoff) & (earlier[None,:] < current[:,None]-1)
                   & active[None,:] & parallel)
        hit = np.any(allowed & (distance_sq <= .05**2),axis=1)
        values.append(float(weights[hit].sum()))
    quarters = []
    for i in range(4):
        t = np.linspace(i/4,(i+1)/4,32)
        quarters.append(np.column_stack([np.interp(t,times,p[:,k]) for k in (0,1)]))
    centroids = np.array([q.mean(axis=0) for q in quarters])
    path = float(np.linalg.norm(np.diff(centroids,axis=0),axis=1).sum())
    spans = [float(np.sqrt(np.max(((q[:,None]-q[None,:])**2).sum(axis=2)))) for q in quarters]
    values += [float(np.var(centroids,axis=0).sum()),path,float(np.mean(spans)),
               float(np.linalg.norm(centroids[-1]-centroids[0]))/path if path else 0.0]
    return dict(zip(FEATURE_NAMES,values))
