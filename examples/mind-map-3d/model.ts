export interface MindNode {
  id: string;
  text: string;
  parent: string | null;
  children: string[];
  collapsed: boolean;
}

export class MindMap {
  nodes = new Map<string, MindNode>();
  rootId: string;
  private nextId = 1;

  constructor(text = 'Mind map') {
    this.rootId = 'node-0';
    this.nodes.set(this.rootId, { id: this.rootId, text, parent: null, children: [], collapsed: false });
  }

  private node(id: string): MindNode {
    const node = this.nodes.get(id);
    if (!node) throw new Error(`Unknown node: ${id}`);
    return node;
  }

  addChild(id: string): string {
    const parent = this.node(id);
    let childId: string;
    do { childId = `node-${this.nextId++}`; } while (this.nodes.has(childId));
    this.nodes.set(childId, { id: childId, text: 'New node', parent: id, children: [], collapsed: false });
    parent.children.push(childId);
    return childId;
  }

  addSibling(id: string): string {
    const node = this.node(id);
    if (node.parent === null) return this.addChild(id);
    const parent = this.node(node.parent);
    const added = this.addChild(parent.id);
    parent.children.pop();
    parent.children.splice(parent.children.indexOf(id) + 1, 0, added);
    return added;
  }

  remove(id: string): string | null {
    const node = this.node(id);
    if (node.parent === null) return null;
    const parent = this.node(node.parent);
    const index = parent.children.indexOf(id);
    const target = parent.children[index - 1] ?? parent.children[index + 1] ?? parent.id;
    parent.children.splice(index, 1);
    const removeSubtree = (key: string): void => {
      const child = this.node(key);
      for (const descendant of child.children) removeSubtree(descendant);
      this.nodes.delete(key);
    };
    removeSubtree(id);
    return target;
  }

  toggleCollapse(id: string): void { const node = this.node(id); node.collapsed = !node.collapsed; }
  setText(id: string, text: string): void { this.node(id).text = text; }

  visible(): MindNode[] {
    const result: MindNode[] = [];
    const visit = (id: string): void => {
      const node = this.node(id);
      result.push(node);
      if (!node.collapsed) node.children.forEach(visit);
    };
    visit(this.rootId);
    return result;
  }

  toJSON(camera: unknown): { version: 1; rootId: string; nodes: MindNode[]; camera: unknown } {
    return { version: 1, rootId: this.rootId, nodes: Array.from(this.nodes.values(), node => ({ ...node, children: [...node.children] })), camera };
  }

  static fromJSON(value: unknown): { map: MindMap; camera: unknown } {
    if (!value || typeof value !== 'object') throw new Error('Invalid mind map');
    const input = value as Record<string, unknown>;
    if (input.version !== 1 || typeof input.rootId !== 'string' || !Array.isArray(input.nodes)) throw new Error('Invalid mind map version or structure');
    const nodes = new Map<string, MindNode>();
    for (const raw of input.nodes) {
      if (!raw || typeof raw !== 'object') throw new Error('Invalid node');
      const n = raw as Record<string, unknown>;
      if (typeof n.id !== 'string' || !n.id || typeof n.text !== 'string' || (n.parent !== null && typeof n.parent !== 'string') || typeof n.collapsed !== 'boolean' || !Array.isArray(n.children) || !n.children.every(c => typeof c === 'string') || nodes.has(n.id)) throw new Error('Invalid or duplicate node');
      nodes.set(n.id, { id: n.id, text: n.text, parent: n.parent as string | null, children: [...n.children] as string[], collapsed: n.collapsed });
    }
    const root = nodes.get(input.rootId);
    if (!root || root.parent !== null || [...nodes.values()].filter(n => n.parent === null).length !== 1) throw new Error('Expected exactly one root');
    const visited = new Set<string>();
    const visit = (id: string): void => {
      if (visited.has(id)) throw new Error('Cycle or duplicate child');
      const node = nodes.get(id);
      if (!node) throw new Error('Unknown child');
      visited.add(id);
      for (const childId of node.children) {
        const child = nodes.get(childId);
        if (!child || child.parent !== id) throw new Error('Inconsistent parent or child');
        visit(childId);
      }
    };
    visit(root.id);
    if (visited.size !== nodes.size) throw new Error('Disconnected node');
    const map = new MindMap();
    map.nodes = nodes;
    map.rootId = root.id;
    return { map, camera: input.camera };
  }
}
