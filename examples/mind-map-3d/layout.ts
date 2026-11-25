import type { MindMap } from './model';

export type Point3 = [number, number, number];

export function layout(map: MindMap, options: { levelGap?: number; radius?: number } = {}): Map<string, Point3> {
  const { levelGap = 320, radius = 140 } = options;
  const result = new Map<string, Point3>();
  const leaves = (id: string): number => {
    const node = map.nodes.get(id)!;
    return node.collapsed || node.children.length === 0 ? 1 : node.children.reduce((sum, child) => sum + leaves(child), 0);
  };
  const visit = (id: string, position: Point3, depth: number): void => {
    result.set(id, position);
    const node = map.nodes.get(id)!;
    if (node.collapsed) return;
    const total = node.children.reduce((sum, child) => sum + leaves(child), 0);
    let angle = 0;
    for (const child of node.children) {
      const span = 2 * Math.PI * leaves(child) / total;
      const midpoint = angle + span / 2;
      const spread = radius * (depth + 1);
      visit(child, [(depth + 1) * levelGap, position[1] + Math.cos(midpoint) * spread, position[2] + Math.sin(midpoint) * spread], depth + 1);
      angle += span;
    }
  };
  visit(map.rootId, [0, 0, 0], 0);
  return result;
}

export function linkTangents(p0: Point3, p1: Point3): [Point3, Point3] {
  const dx = (p1[0] - p0[0]) / 2;
  return [[dx, 0, 0], [dx, 0, 0]];
}
