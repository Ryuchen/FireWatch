import {forceCollide, forceLink, forceManyBody, forceSimulation, forceX, forceY} from 'd3-force';

// Simulate each connected group independently, then pack groups without adding artificial links.
export function mindPositions(graph, saved = {}) {
  const positions = new Map(), visited = new Set();
  const columns = Math.max(900, Math.sqrt(graph.nodes.size) * 320);
  let x = 0, y = 0, rowHeight = 0;
  for (const id of graph.nodes.keys()) {
    if (visited.has(id)) continue;
    const group = [id], edges = [];
    visited.add(id);
    for (const key of group) {
      for (const peer of graph.neighbors.get(key)) {
        if (key < peer.id) edges.push({source: key, target: peer.id});
        if (visited.has(peer.id)) continue;
        visited.add(peer.id);
        group.push(peer.id);
      }
    }
    const points = group.map(key => ({id: key}));
    const sim = forceSimulation(points).stop()
      .force('links', forceLink(edges).id(p => p.id).distance(320))
      .force('repulsion', forceManyBody().strength(-350))
      .force('x', forceX(0).strength(0.035)).force('y', forceY(0).strength(0.035))
      .force('spacing', forceCollide(146).iterations(2));
    sim.tick(90);
    const left = Math.min(...points.map(p => p.x)), top = Math.min(...points.map(p => p.y));
    const width = Math.max(...points.map(p => p.x)) - left + 270;
    if (x && x + width > columns) { x = 0; y += rowHeight + 70; rowHeight = 0; }
    for (const p of points) {
      const prior = saved?.[p.id];
      positions.set(p.id, prior && Number.isFinite(prior.x) && Number.isFinite(prior.y) ? prior : {x: x + p.x - left, y: y + p.y - top});
    }
    rowHeight = Math.max(rowHeight, Math.max(...points.map(p => p.y)) - top + 150);
    x += width + 60;
  }
  return positions;
}
