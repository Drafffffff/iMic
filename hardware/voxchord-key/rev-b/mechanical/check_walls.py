"""Screen the actual exported print meshes for thin opposing walls (mm).

All triangle centroids plus deterministic area-weighted surface samples.
A ray starts just inside a face and must exit through an opposing face
within 35 degrees of antiparallel. This rejects grazing edge hits.
This sampling screen cannot certify all thicknesses or process capability.
"""
import argparse
import math
from pathlib import Path

import manifold3d as mf
import numpy as np
import trimesh

PARTS = ('base', 'lid', 'keycap', 'lightpipe', 'tray')
LIMIT = .80
OPPOSING = -math.cos(math.radians(35))
EPS = .0001
REACH = 4.0


def scan(path, density):
    mesh = trimesh.load_mesh(path)
    if not (mesh.is_watertight and mesh.is_volume):
        raise ValueError(f'Open mesh: {path}')
    solid = mf.Manifold(mf.Mesh(np.asarray(mesh.vertices, dtype=np.float32),
                                np.asarray(mesh.faces, dtype=np.uint32)))
    if solid.status() != mf.Error.NoError or len(solid.decompose()) != 1:
        raise ValueError(f'Invalid solid: {path}')
    pts, idx = trimesh.sample.sample_surface(mesh, math.ceil(mesh.area*density), seed=314)
    samples = np.vstack((mesh.triangles_center, pts))
    normals = np.vstack((mesh.face_normals, mesh.face_normals[idx]))
    accepted = violations = 0
    minimum, point = math.inf, None
    for (x, y, z), (a, b, c) in zip(samples.tolist(), normals.tolist()):
        hits = solid.ray_cast((x-EPS*a, y-EPS*b, z-EPS*c),
                              (x-REACH*a, y-REACH*b, z-REACH*c))
        if not hits:
            continue
        hit = hits[0]
        u, v, w = hit.normal
        if a*u + b*v + c*w > OPPOSING:
            continue
        accepted += 1
        depth = EPS + (REACH-EPS)*hit.distance
        violations += depth < LIMIT
        if depth < minimum:
            minimum, point = depth, (x, y, z)
    if not accepted:
        raise ValueError(f'No opposing faces detected: {path}')
    print(f'{path.name:14} {len(samples):7} shots  {accepted:7} opposing  '
          f'{violations:6} below {LIMIT:.2f}  min {minimum:.4f} mm '
          f'at {tuple(round(v, 3) for v in point)}')
    return violations


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stl', type=Path, nargs='?',
                        default=Path(__file__).parent/'reinforced'/'stl')
    parser.add_argument('--density', type=int, default=40, help='extra samples/mm²')
    args = parser.parse_args()
    if args.density < 1:
        parser.error('density must be positive')
    count = sum(scan(args.stl/(name+'.stl'), args.density) for name in PARTS)
    if count:
        raise SystemExit(f'{count} samples below the local thickness limit.')
