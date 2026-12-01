// zsx runtime: the TypeScript component API.
//
// This is the JS side of `src/zsx/host.zig` (see the `__zsx_commit` and
// `__zsx_dispatch` natives there): a small Solid-style reactive core plus
// the `h`/`mount` machinery that turns components into a JSON tree the
// host renders with zui. It mirrors the public API of nsh (Native Shell):
//
//   signal(0).set(1)            reactive value (read by calling it)
//   memo(() => a() + b())       cached derivation
//   effect(() => { ... })       side effect that reruns on dependency change
//   h(View, { style, onPress }, ...children)   the JSX factory
//   mount(() => <App />)        commit the tree to the host
//
// The host evaluates this file before any component code, so everything
// below is also available as a global to plain-JS components (no bundler
// needed). TSX components just use these globals; types live in zsx.d.ts.

"use strict";

var __commit = globalThis.__zsx_commit;
var __log = globalThis.__zsx_log;

// ----------------------------------------------------------------------
// Reactive core
// ----------------------------------------------------------------------

// The computation whose body is currently running: every `read` registers
// it as an observer of the source it touches. `null` outside a computation.
var active = null;

// Notify every still-subscribed observer of `source` that the source
// changed. A snapshot is taken first: a reporter may unsubscribe (an
// effect that left the tree) while the loop runs.
//
// Inside `batch()` the observers are collected and run once at the end.
// A native event handler often writes several signals (a ContextMenu sets
// its pointer, closes other panels, opens itself); without batching each
// write re-rendered and JSON-serialized the whole component tree, which is
// what made menu hover and fast typing fall behind the pointer.
var batch_depth = 0;
var pending_observers = new Set();

function notify(source) {
  var snapshot = Array.from(source.observers);
  for (var i = 0; i < snapshot.length; i++) {
    var observer = snapshot[i];
    if (!source.observers.has(observer)) continue;
    if (batch_depth > 0) pending_observers.add(observer);
    else observer.run();
  }
}

function observerAlive(observer) {
  var deps = observer.deps;
  if (!deps) return false;
  var alive = false;
  deps.forEach(function (dep) {
    if (dep.observers.has(observer)) alive = true;
  });
  return alive;
}

function flushPendingObservers() {
  while (pending_observers.size > 0) {
    var queued = Array.from(pending_observers);
    pending_observers.clear();
    for (var i = 0; i < queued.length; i++) {
      var observer = queued[i];
      // An effect disposed since it was queued must not resurrect.
      if (!observerAlive(observer)) continue;
      observer.run();
    }
  }
}

function batch(fn) {
  batch_depth++;
  try {
    return fn();
  } finally {
    batch_depth--;
    if (batch_depth === 0) flushPendingObservers();
  }
}
globalThis.batch = batch;

function Signal(initial) {
  this.value = initial;
  this.observers = new Set();
}

Signal.prototype.read = function () {
  if (active !== null) {
    active.deps.add(this);
    this.observers.add(active);
  }
  return this.value;
};

Signal.prototype.write = function (next) {
  if (Object.is(next, this.value)) return next;

  this.value = next;
  notify(this);
  return next;
};

Signal.prototype.update = function (transform) {
  return this.write(transform(this.value));
};

// A reactive function with cached output: its `read` tracks downstream
// observers, so invalidation propagates source -> memo -> effect.
function Computation(fn) {
  this.fn = fn;
  this.deps = new Set();
  this.observers = new Set();
  this.value = undefined;
}

Computation.prototype.read = function () {
  if (active !== null) {
    active.deps.add(this);
    this.observers.add(active);
  }
  return this.value;
};

Computation.prototype.run = function () {
  var previous = Array.from(this.deps);
  this.deps.clear();
  for (var i = 0; i < previous.length; i++) {
    previous[i].observers.delete(this);
  }
  var outer = active;
  active = this;
  var before = this.value;
  try {
    this.value = this.fn();
  } finally {
    active = outer;
  }
  // Only propagate when the cached value actually changed: an unchanged
  // memo does not wake its observers.
  if (!Object.is(before, this.value)) notify(this);
};

function signal(initial) {
  var source = new Signal(initial);
  var read = function () {
    return source.read();
  };
  read.set = function (next) {
    return source.write(next);
  };
  read.update = function (transform) {
    return source.update(transform);
  };
  return read;
}

function memo(fn) {
  var computation = new Computation(fn);
  computation.run();
  return function () {
    return computation.read();
  };
}

function effect(fn) {
  var computation = new Computation(fn);
  computation.run();
  return function dispose() {
    var deps = Array.from(computation.deps);
    for (var i = 0; i < deps.length; i++) {
      deps[i].observers.delete(computation);
    }
  };
}

// ----------------------------------------------------------------------
// Elements
// ----------------------------------------------------------------------

// The intrinsic component kinds the host knows how to render (bridge.zig).
var View = "View";
var Text = "Text";
var Img = "Img";
var Input = "Input";

// Handler ids cross the boundary as plain integers: closures cannot.
var nextHandlerId = 1;
var handlers = new Map();

function registerHandler(fn) {
  if (typeof fn !== "function") return undefined;
  var id = nextHandlerId++;
  handlers.set(id, fn);
  return id;
}

function collectChildren(out, child) {
  if (child === null || child === undefined || typeof child === "boolean") {
    return;
  }
  if (Array.isArray(child)) {
    for (var i = 0; i < child.length; i++) {
      collectChildren(out, child[i]);
    }
    return;
  }
  if (typeof child === "string" || typeof child === "number") {
    // Bare text becomes a Text node, so components never need a <Text>
    // wrapper for literal strings.
    out.push({ type: Text, text: String(child), style: null, children: [] });
    return;
  }
  out.push(child);
}

function h(type, props) {
  var children = [];
  for (var i = 2; i < arguments.length; i++) {
    collectChildren(children, arguments[i]);
  }

  // A component is a plain function: it receives the props (with
  // `children` added when there are any) and returns a node.
  if (typeof type === "function") {
    var component_props = props || {};
    if (children.length > 0) component_props.children = children;
    var rendered = type(component_props);
    return rendered || { type: View, style: null, children: [] };
  }

  var node = { type: type, style: null, children: children };
  if (props) {
    if (props.style) node.style = props.style;
    if (typeof props.onPress === "function") {
      node.onPress = registerHandler(props.onPress);
    }
    if (props.text !== undefined && props.text !== null) {
      node.text = String(props.text);
    }
    if (props.src !== undefined && props.src !== null) {
      node.src = String(props.src);
    }
  }
  // A <Text> node's text arrives as children (`<Text>{value}</Text>`):
  // collectChildren already turned strings and numbers into Text nodes,
  // so join their text into this node's own text. Nested <Text> (a styled
  // run inside a paragraph) concatenates the same way.
  if (type === Text) {
    var text = node.text || "";
    var rest = [];
    for (var j = 0; j < children.length; j++) {
      var child = children[j];
      if (child && child.type === Text) {
        text += child.text || "";
      } else if (child) {
        rest.push(child);
      }
    }
       // Keep the text key only when there is text: an empty `text` would
    // shadow a `value` prop at the bridge (the bridge reads `text` first).
    if (text) { node.text = text; } else { delete node.text; }
    node.children = rest;
  }
  // An <Input> is a controlled field rendered by the host's native editor
  // (see `components/field.zig`): `value` is what the editor adopts,
  // `onInput` is called back with the edited text, `onSubmit` on
  // Ctrl+Enter. The editing state (text, caret, undo) stays on the host
  // side, where glyph measurement, the clipboard and the IME live.
  if (type === Input) {
    node.children = [];
    node.key = (props && props.key) || "(default-input)";
    if (props) {
      if (props.value !== undefined && props.value !== null) {
        node.text = String(props.value);
      }
      if (props.placeholder) node.placeholder = String(props.placeholder);
      if (props.multiline) node.multiline = true;
      if (props.autofocus) node.autofocus = true;
      if (props.password) node.password = true;
      if (props.stickyFocus) node.stickyFocus = true;
      if (typeof props.onInput === "function") {
        node.onInput = registerHandler(props.onInput);
      }
      if (typeof props.onSubmit === "function") {
        node.onSubmit = registerHandler(props.onSubmit);
      }
    }
    return node;
  }
  // Registered components (Button / Image / Canvas / SqlEditor / Split /
  // Chart / Textarea / ...) and the HTML-style tags (div / p / h1 / ul /
  // a / code / ... - the bridge maps those onto ui.html.*): every `on*`
  // function prop becomes a handler id, every other prop passes through
  // verbatim for the component (or the bridge) to read.
  if (typeof type === "string") {
    if (props) {
      node.key = props.key;
      for (var k in props) {
        if (k === "style" || k === "key" || k === "children") continue;
        var v = props[k];
        if (typeof v === "function") {
          node[k] = registerHandler(v);
        } else if (v !== undefined && v !== null) {
          node[k] = v;
        }
      }
    }
    return node;
  }
  return node;
}

// The host's event natives: the engine thread routes UI events by the
// handler ids registered above. `__zsx_input` is the native editor's
// text updates (the `onInput` prop); `__zsx_dispatch` is everything wired
// through `onPress` and `onSubmit`.
globalThis.__zsx_input = function (id, text) {
  var fn = handlers.get(id);
  if (fn) batch(function () { fn(text); });
};

// Commit the app's tree to the host, and re-commit it whenever a signal
// the tree reads changes.
//
// `root` is the app's *setup*: it runs ONCE (that is where `signal` calls
// belong), and returns either a tree (a stateless app) or a *render
// closure* that builds the tree. Only the render closure re-runs on
// invalidation - re-running the setup would create a fresh signal world
// and detach the handlers from the state they mutate, the way components
// behave in Solid and nsh.
function mount(root) {
  var render = typeof root === "function" ? root() : root;
  effect(function () {
    var node = typeof render === "function" ? render() : render;
    if (node === null || node === undefined) {
      __commit('{"type":"View","style":null,"children":[]}');
      return;
    }
    __commit(JSON.stringify(node));
  });
}

// The host calls this with a handler id (zui press -> engine thread).
// Pointer events also carry the window-logical coordinates, so closures
// that care - `onContextMenu` placing a menu at the click point - receive
// them; handlers that ignore the arguments are unaffected.
globalThis.__zsx_dispatch = function (id, x, y) {
  var fn = handlers.get(id);
  if (fn) {
    batch(function () { fn(x, y); });
  } else {
    __log("zsx: no handler for id " + id);
  }
};

// ----------------------------------------------------------------------
// Host calls: zsx.call(op, payload) -> Promise<string>
// ----------------------------------------------------------------------
//
// The component side of the host API (`__zsx_host_request` on the Zig
// side): an op name plus a JSON payload is handed to the app's call
// handler, which answers from wherever it does the work (its own worker
// threads included) by resolving the promise here. nsh calls this shape
// host capabilities; v0.1 exposes every op the host registered.

var __request = globalThis.__zsx_host_request;
var next_seq = 1;
var pending_calls = new Map();

globalThis.__zsx_resolve = function (seq, ok, json) {
  var entry = pending_calls.get(seq);
  if (entry === undefined) return;
  pending_calls.delete(seq);
  if (ok) {
    entry.resolve(json);
  } else {
    entry.reject(json);
  }
};

var zsx = {
  /// Call into the host. `payload` may be a string (used verbatim) or any
  /// JSON-serializable value. Resolves with the reply's JSON string, or
  /// rejects with the failure message.
  call: function (op, payload) {
    return new Promise(function (resolve, reject) {
      var seq = next_seq++;
      pending_calls.set(seq, { resolve: resolve, reject: reject });
      var body = payload === undefined || payload === null
        ? ""
        : typeof payload === "string"
          ? payload
          : JSON.stringify(payload);
      __request(op, body, seq);
    });
  },
  log: function (message) {
    __log(message);
  },
};

// A console shim so component code can `console.log` in any build.
var console_safe = globalThis.console;
if (!console_safe) {
  console_safe = {
    log: function () {
      __log(Array.prototype.join.call(arguments, " "));
    },
  };
  globalThis.console = console_safe;
}

// ---- globals (also the contract plain-JS components rely on) ----
globalThis.signal = signal;
globalThis.memo = memo;
globalThis.effect = effect;
globalThis.h = h;
globalThis.mount = mount;
globalThis.View = View;
globalThis.Text = Text;
globalThis.Img = Img;
globalThis.Input = Input;
globalThis.Textarea = "Textarea";
globalThis.Button = "Button";
globalThis.Image = "Image";
globalThis.Canvas = "Canvas";
globalThis.SqlEditor = "SqlEditor";
globalThis.Split = "Split";
globalThis.Chart = "Chart";
globalThis.P = "P";
globalThis.Span = "Span";
globalThis.SelectableText = "SelectableText";
globalThis.Scroll = "Scroll";
globalThis.Form = "Form";
globalThis.Table = "Table";
globalThis.DataGrid = "DataGrid";
globalThis.Ticker = "Ticker";
globalThis.StartupHotkey = "StartupHotkey";
globalThis.Tree = "Tree";
globalThis.Tabs = "Tabs";
globalThis.WindowBar = "WindowBar";
globalThis.zsx = zsx;
