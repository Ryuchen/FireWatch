// Lay out the full tree so collapsing or focusing a branch keeps card positions stable.
export function mindPositions(root, saved = {}) {
  const positions = new Map();
  let row = 0;
  function place(node, depth) {
    const children = node.children.map(child => place(child, depth + 1));
    const y = children.length ? (children[0] + children.at(-1)) / 2 : row++ * 184;
    positions.set(node.id, saved[node.id] ?? {x: depth * 292, y});
    return y;
  }
  place(root, 0);
  return positions;
}
