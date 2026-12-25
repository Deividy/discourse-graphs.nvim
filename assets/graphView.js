(() => {
  const SVG = "http://www.w3.org/2000/svg";
  const LINK_LENGTH = 220;
  const REPULSION = 60000;
  const SPRING = 0.06;
  const GRAVITY = 0.012;
  const MAX_TICKS = 400;
  const PAIR_BUDGET = 40000000;
  const MAX_STEP = 60;
  const GOLDEN_ANGLE = 2.399963;
  const FIT_MARGIN = 90;
  const MIN_VIEW = 500;
  const ZOOM_STEP = 1.1;
  const DRAG_THRESHOLD = 4;
  const LINE_CHARACTERS = 26;
  const MAX_LABEL_LINES = 2;
  const ARROW_LENGTH = 10;
  const ARROW_HALF_WIDTH = 5;

  const { nodes, relations } = JSON.parse(
    document.getElementById("data").textContent,
  );
  const svg = document.getElementById("graph");
  const details = document.getElementById("details");
  const search = document.getElementById("search");
  const hiddenTypes = new Set();
  let view = { x: 0, y: 0, width: MIN_VIEW, height: MIN_VIEW };
  let selected = null;

  const element = (name, attributes = {}, text = "") => {
    const created = document.createElement(name);
    Object.entries(attributes).forEach(([key, value]) =>
      created.setAttribute(key, value),
    );
    created.textContent = text;
    return created;
  };

  const shape = (name, attributes = {}, text = "") => {
    const created = document.createElementNS(SVG, name);
    Object.entries(attributes).forEach(([key, value]) =>
      created.setAttribute(key, value),
    );
    created.textContent = text;
    return created;
  };

  const swatch = (color) => {
    const dot = element("span", { class: "swatch" });
    dot.style.background = color;
    return dot;
  };

  const linkedTo = (node) =>
    relations.filter(
      (relation) => relation.source === node || relation.destination === node,
    );

  const push = (node, x, y) => {
    node.moveX += x;
    node.moveY += y;
  };

  const repel = (first, second) => {
    const x = first.x - second.x || 0.1;
    const y = first.y - second.y || 0.1;
    const force = REPULSION / Math.max(x * x + y * y, 100);
    const distance = Math.hypot(x, y);
    push(first, (x / distance) * force, (y / distance) * force);
    push(second, (-x / distance) * force, (-y / distance) * force);
  };

  const attract = ({ source, destination }) => {
    const x = destination.x - source.x;
    const y = destination.y - source.y;
    const distance = Math.hypot(x, y) || 1;
    const force = (distance - LINK_LENGTH) * SPRING;
    push(source, (x / distance) * force, (y / distance) * force);
    push(destination, (-x / distance) * force, (-y / distance) * force);
  };

  const settle = (cooling) => {
    nodes.forEach((node) => {
      push(node, -node.x * GRAVITY, -node.y * GRAVITY);
      const length = Math.hypot(node.moveX, node.moveY) || 1;
      const step = Math.min(length, MAX_STEP * cooling);
      node.x += (node.moveX / length) * step;
      node.y += (node.moveY / length) * step;
      node.moveX = 0;
      node.moveY = 0;
    });
  };

  const layOut = () => {
    nodes.forEach((node, index) => {
      const distance = 40 * Math.sqrt(index + 1);
      node.x = distance * Math.cos(index * GOLDEN_ANGLE);
      node.y = distance * Math.sin(index * GOLDEN_ANGLE);
      node.moveX = 0;
      node.moveY = 0;
    });
    const pairs = Math.max(1, (nodes.length * nodes.length) / 2);
    const ticks = Math.max(20, Math.min(MAX_TICKS, PAIR_BUDGET / pairs));
    for (let tick = 0; tick < ticks; tick += 1) {
      nodes.forEach((node, index) => {
        for (let other = index + 1; other < nodes.length; other += 1) {
          repel(node, nodes[other]);
        }
      });
      relations.forEach(attract);
      settle(1 - tick / ticks);
    }
  };

  const wrapTitle = (title) => {
    const lines = [""];
    title.split(/\s+/).forEach((word) => {
      const line = lines[lines.length - 1];
      if (line && line.length + word.length >= LINE_CHARACTERS) {
        lines.push(word);
        return;
      }
      lines[lines.length - 1] = line ? `${line} ${word}` : word;
    });
    const shown = lines
      .slice(0, MAX_LABEL_LINES)
      .map((line) =>
        line.length > LINE_CHARACTERS
          ? `${line.slice(0, LINE_CHARACTERS - 1)}…`
          : line,
      );
    if (lines.length > MAX_LABEL_LINES) {
      shown[MAX_LABEL_LINES - 1] += "…";
    }
    return shown;
  };

  const placeRelation = (relation) => {
    const { source, destination, group } = relation;
    const x = destination.x - source.x;
    const y = destination.y - source.y;
    const distance = Math.hypot(x, y) || 1;
    const unitX = x / distance;
    const unitY = y / distance;
    const tipX = destination.x - unitX * (destination.radius + 3);
    const tipY = destination.y - unitY * (destination.radius + 3);
    const baseX = tipX - unitX * ARROW_LENGTH;
    const baseY = tipY - unitY * ARROW_LENGTH;
    const [line, arrow, label] = group.children;
    line.setAttribute("x1", source.x);
    line.setAttribute("y1", source.y);
    line.setAttribute("x2", baseX);
    line.setAttribute("y2", baseY);
    arrow.setAttribute(
      "points",
      [
        [tipX, tipY],
        [baseX - unitY * ARROW_HALF_WIDTH, baseY + unitX * ARROW_HALF_WIDTH],
        [baseX + unitY * ARROW_HALF_WIDTH, baseY - unitX * ARROW_HALF_WIDTH],
      ].join(" "),
    );
    const offset = relation.siblingIndex * 14;
    label.setAttribute("x", (source.x + destination.x) / 2);
    label.setAttribute("y", (source.y + destination.y) / 2 + offset);
  };

  const placeNode = (node) => {
    node.group.setAttribute("transform", `translate(${node.x} ${node.y})`);
  };

  const writeView = () => {
    svg.setAttribute(
      "viewBox",
      [view.x, view.y, view.width, view.height].join(" "),
    );
  };

  const isShown = (node) => !hiddenTypes.has(node.type);

  const fit = () => {
    const shown = nodes.filter(isShown);
    if (shown.length === 0) {
      return;
    }
    const xs = shown.map((node) => node.x);
    const ys = shown.map((node) => node.y);
    const left = Math.min(...xs) - FIT_MARGIN;
    const top = Math.min(...ys) - FIT_MARGIN;
    const width = Math.max(...xs) + FIT_MARGIN - left;
    const height = Math.max(...ys) + FIT_MARGIN - top;
    const viewWidth = Math.max(width, MIN_VIEW);
    const viewHeight = Math.max(height, MIN_VIEW);
    view = {
      x: left - (viewWidth - width) / 2,
      y: top - (viewHeight - height) / 2,
      width: viewWidth,
      height: viewHeight,
    };
    writeView();
  };

  const update = () => {
    const query = search.value.trim().toLowerCase();
    const isMatch = (node) =>
      `${node.title}\n${node.body}\n${node.code.join("\n")}`
        .toLowerCase()
        .includes(query);
    const near = new Set([selected]);
    if (selected) {
      linkedTo(selected).forEach((relation) => {
        near.add(relation.source);
        near.add(relation.destination);
      });
    }
    nodes.forEach((node) => {
      const isFaded = query ? !isMatch(node) : selected && !near.has(node);
      node.isFaded = Boolean(isFaded);
      node.group.classList.toggle("hidden", !isShown(node));
      node.group.classList.toggle("faded", node.isFaded);
      node.group.classList.toggle("selected", node === selected);
    });
    relations.forEach(({ source, destination, group }) => {
      const isHidden = !isShown(source) || !isShown(destination);
      const isOutside =
        !query && selected && source !== selected && destination !== selected;
      group.classList.toggle("hidden", isHidden);
      group.classList.toggle(
        "faded",
        Boolean(source.isFaded || destination.isFaded || isOutside),
      );
    });
  };

  const addSection = (title, content) => {
    details.append(element("h3", {}, title), content);
  };

  const showSummary = () => {
    details.replaceChildren(
      element(
        "p",
        {},
        `${nodes.length} nodes, ${relations.length} relations. Click a node to read it. Drag to move, scroll to zoom.`,
      ),
    );
  };

  const select = (node) => {
    selected = node;
    update();
    if (!node) {
      showSummary();
      return;
    }
    const kind = element("div", { class: "kind" });
    kind.append(swatch(node.color), node.type);
    details.replaceChildren(kind, element("h2", {}, node.title));

    const linked = linkedTo(node);
    if (linked.length > 0) {
      const list = element("ul");
      linked.forEach((relation) => {
        const isSource = relation.source === node;
        const other = isSource ? relation.destination : relation.source;
        const item = element("li");
        const button = element("button", { type: "button" }, other.title);
        button.addEventListener("click", () => select(other));
        item.append(
          `${isSource ? relation.label : relation.complement} `,
          button,
        );
        list.append(item);
      });
      addSection("Relations", list);
    }
    if (node.code.length > 0) {
      const list = element("ul");
      node.code.forEach((location) => {
        const item = element("li");
        item.append(element("code", {}, location));
        list.append(item);
      });
      addSection("Code", list);
    }
    if (node.body) {
      addSection("Content", element("pre", {}, node.body));
    }
    details.scrollTop = 0;
  };

  const drawRelation = (relation) => {
    relation.group = shape("g", {
      class: relation.isTentative ? "relation tentative" : "relation",
    });
    relation.group.append(
      shape("line", { stroke: relation.color }),
      shape("polygon", { fill: relation.color }),
      shape("text", {}, relation.label),
    );
    svg.append(relation.group);
    placeRelation(relation);
  };

  const drawNode = (node) => {
    node.group = shape("g", {
      class: "node",
      tabindex: 0,
      role: "button",
      "aria-label": `${node.type}: ${node.title}`,
    });
    node.group.append(
      shape("title", {}, node.title),
      shape("circle", { r: node.radius, fill: node.color }),
    );
    wrapTitle(node.title).forEach((line, index) => {
      const y = node.radius + 16 + index * 15;
      node.group.append(shape("text", { y }, line));
    });
    node.group.addEventListener("keydown", (event) => {
      if (event.key === "Enter" || event.key === " ") {
        event.preventDefault();
        select(node);
      }
    });
    svg.append(node.group);
    placeNode(node);
  };

  const drawTypes = () => {
    const types = new Map();
    nodes.forEach(({ type, color }) => {
      const count = types.has(type) ? types.get(type).count : 0;
      types.set(type, { color, count: count + 1 });
    });
    types.forEach(({ color, count }, type) => {
      const label = element("label");
      const box = element("input", { type: "checkbox" });
      box.checked = true;
      box.addEventListener("change", () => {
        if (box.checked) {
          hiddenTypes.delete(type);
        } else {
          hiddenTypes.add(type);
        }
        update();
      });
      label.append(box, swatch(color), `${type} (${count})`);
      document.getElementById("types").append(label);
    });
  };

  const getScale = () => {
    const area = svg.getBoundingClientRect();
    return Math.max(view.width / area.width, view.height / area.height);
  };

  const handlePointerDown = (event) => {
    if (event.button !== 0) {
      return;
    }
    const start = { x: event.clientX, y: event.clientY };
    const node = nodes.find(({ group }) => group.contains(event.target));
    const origin = node ? { x: node.x, y: node.y } : { x: view.x, y: view.y };
    let hasMoved = false;
    svg.setPointerCapture(event.pointerId);

    const handleMove = (move) => {
      const x = move.clientX - start.x;
      const y = move.clientY - start.y;
      hasMoved = hasMoved || Math.hypot(x, y) > DRAG_THRESHOLD;
      if (!hasMoved) {
        return;
      }
      const scale = getScale();
      if (!node) {
        view.x = origin.x - x * scale;
        view.y = origin.y - y * scale;
        writeView();
        return;
      }
      node.x = origin.x + x * scale;
      node.y = origin.y + y * scale;
      placeNode(node);
      linkedTo(node).forEach(placeRelation);
    };
    const stop = () => {
      svg.removeEventListener("pointermove", handleMove);
      svg.removeEventListener("pointerup", handleUp);
      svg.removeEventListener("pointercancel", stop);
    };
    const handleUp = () => {
      stop();
      if (!hasMoved) {
        select(node ?? null);
      }
    };
    svg.addEventListener("pointermove", handleMove);
    svg.addEventListener("pointerup", handleUp);
    svg.addEventListener("pointercancel", stop);
  };

  const handleWheel = (event) => {
    event.preventDefault();
    const area = svg.getBoundingClientRect();
    const scale = getScale();
    const factor = event.deltaY > 0 ? ZOOM_STEP : 1 / ZOOM_STEP;
    const fromCenterX = (event.clientX - area.left - area.width / 2) * scale;
    const fromCenterY = (event.clientY - area.top - area.height / 2) * scale;
    const centerX = view.x + view.width / 2 + fromCenterX * (1 - factor);
    const centerY = view.y + view.height / 2 + fromCenterY * (1 - factor);
    const width = view.width * factor;
    const height = view.height * factor;
    view = { x: centerX - width / 2, y: centerY - height / 2, width, height };
    writeView();
  };

  const pairCounts = new Map();
  relations.forEach((relation) => {
    const pair = [relation.source, relation.destination].sort().join(" ");
    relation.siblingIndex = pairCounts.get(pair) ?? 0;
    pairCounts.set(pair, relation.siblingIndex + 1);
    relation.source = nodes[relation.source];
    relation.destination = nodes[relation.destination];
  });
  nodes.forEach((node) => {
    node.radius = 11 + Math.min(12, 2 * linkedTo(node).length);
  });

  layOut();
  relations.forEach(drawRelation);
  nodes.forEach(drawNode);
  drawTypes();
  fit();
  showSummary();

  search.addEventListener("input", update);
  document.getElementById("reset").addEventListener("click", fit);
  svg.addEventListener("pointerdown", handlePointerDown);
  svg.addEventListener("wheel", handleWheel, { passive: false });
})();
