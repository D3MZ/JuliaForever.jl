const find = selector => document.querySelector(selector);
const state = { sessions: new Map(), active: sessionStorage.getItem("juliaforever.session") ?? "", components: [], model: {}, cursor: 0, connected: false, filter: "All", isFollowing: true, isSending: false, isClosing: false };
const running = new Set(["Running", "Streaming", "Scheduled", "Queued", "Stopping"]);
const paths = {
  plus: "M9 3v12M3 9h12", close: "m4 4 10 10M14 4 4 14", search: "M13 8a5 5 0 1 1-10 0 5 5 0 0 1 10 0Zm-1 4 4 4",
  components: "M2.5 2.5h5v5h-5zM10.5 2.5h5v5h-5zM2.5 10.5h5v5h-5zM10.5 10.5h5v5h-5z", sidebar: "M2 3h14v12H2zM7 3v12",
  command: "M6 6V4a2 2 0 1 0-2 2h8a2 2 0 1 0-2-2v8a2 2 0 1 0 2-2H4a2 2 0 1 0 2 2V6", chevron: "m5 7 4 4 4-4",
  up: "M9 14V4m-5 5 5-5 5 5", down: "M9 4v10m-5-5 5 5 5-5", stop: "M4 4h10v10H4z", chat: "M3 3h12v9H7l-4 3V3Z",
  copy: "M6 6h9v9H6zM12 6V3H3v9h3", tool: "m6 5-4 4 4 4m6-8 4 4-4 4M10 3 8 15", check: "m4 9 3 3 7-7",
};

function icon(name) {
  const result = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  result.setAttribute("viewBox", "0 0 18 18");
  result.setAttribute("aria-hidden", "true");
  const path = document.createElementNS(result.namespaceURI, "path");
  path.setAttribute("d", paths[name] ?? paths.components);
  result.append(path);
  return result;
}

function element(tag, attributes = {}, ...children) {
  const result = document.createElement(tag);
  Object.entries(attributes).forEach(([name, value]) => result.setAttribute(name, value));
  result.append(...children);
  return result;
}

document.querySelectorAll("[data-icon]").forEach(target => target.append(icon(target.dataset.icon)));
const transcript = find("#transcript");
const message = find("#message");
const componentsDialog = find("#components-dialog");
const commandsDialog = find("#commands-dialog");
const modelDialog = find("#model-dialog");

async function request(path, options = {}) {
  const target = state.active && (path === "/runs" || path === "/state") ? { "X-JuliaForever-Session": state.active } : {};
  const response = await fetch(path, { ...options, headers: { "X-JuliaForever": "web", ...target, ...options.headers } });
  const data = await response.json();
  if (!response.ok) throw new Error(data.error ?? `Request failed (${response.status}).`);
  return data;
}

let toastTimer;
function notify(text, isError = false) {
  const toast = find("#toast");
  toast.textContent = text;
  toast.dataset.error = String(isError);
  toast.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { toast.hidden = true; }, isError ? 6000 : 3000);
}

function connect(isConnected) {
  state.connected = isConnected;
  find("#connection-label").textContent = isConnected ? "Connected" : "Reconnecting";
  find("#connection-dot").dataset.status = isConnected ? "connected" : "reconnecting";
  find("#notice-bar").hidden = isConnected;
  find("#notice-bar").textContent = "Connection lost. Reconnecting… Your draft is preserved.";
  renderComposer();
}

function session(id) {
  if (!state.sessions.has(id)) state.sessions.set(id, { id, events: [], streaming: "", status: "Ready" });
  return state.sessions.get(id);
}

function titleOf(value) {
  const prompt = value.events.find(event => event.type === "UserMessage")?.content;
  return String(prompt ?? value.title ?? (value.id.startsWith("session-") ? "New session" : value.id)).split("\n")[0];
}

function acceptCatalogue(data) {
  state.components = data.components;
  find("#component-count").textContent = state.components.length;
  if (componentsDialog.open) renderComponents();
}

function acceptSnapshot(snapshot) {
  if ((snapshot.cursor ?? state.cursor) >= state.cursor) snapshot.sessions.forEach(value => state.sessions.set(value.id, { streaming: "", ...value }));
  state.active = snapshot.sessions.some(value => value.id === state.active) ? state.active : snapshot.active || snapshot.sessions[0]?.id || "main";
  sessionStorage.setItem("juliaforever.session", state.active);
  state.model = snapshot.model;
  state.cursor = Math.max(snapshot.cursor ?? state.cursor, state.cursor);
  if (snapshot.components) acceptCatalogue(snapshot);
  scheduleRender();
}

const notices = {
  started(value) { value.status = "Running"; },
  delta(value, event) { if (event.value.kind === "text") value.streaming += event.value.text; value.status = "Streaming"; },
  commit(value, event) { value.events = event.value.events; value.streaming = ""; value.status = "Running"; },
  finished(value, event) { value.events = event.value.events; value.streaming = ""; value.status = value.status === "Stopping" ? "Stopped" : "Complete"; find("#announcements").textContent = `${titleOf(value)} completed.`; },
  snapshot(value, event) { value.events = event.value.events; },
  usage(value, event) { if (typeof event.value === "object") value.usage = event.value; },
};

function accept(event) {
  if (event.kind === "components") return acceptCatalogue(event.value);
  if (event.kind === "status") return notify(String(event.value));
  if (!event.session) return;
  const value = session(event.session);
  value.run = event.run;
  notices[event.kind]?.(value, event);
  if (event.kind === "finished") request("/components").then(acceptCatalogue).catch(error => notify(error.message, true));
  scheduleRender();
}

let frame = 0;
function scheduleRender() {
  if (frame) return;
  frame = requestAnimationFrame(() => { frame = 0; renderSessions(); renderTranscript(); renderComposer(); });
}

function renderSessions() {
  const search = find("#session-search").value.toLowerCase();
  const sessions = [...state.sessions.values()];
  find("#session-count").textContent = sessions.length;
  const buttons = sessions.filter(value => `${titleOf(value)} ${value.id}`.toLowerCase().includes(search)).map(value => {
    const label = element("span", { class: "session-name" }, titleOf(value));
    label.append(element("span", { class: "session-preview" }, value.id.startsWith("session-") ? value.status : `${value.id} · ${value.status}`));
    const button = element("button", { class: "session-button", "aria-current": String(value.id === state.active), "data-session": value.id, title: titleOf(value) }, icon("chat"), label);
    if (running.has(value.status)) button.append(element("span", { class: "session-live", "aria-label": "Running" }));
    button.onclick = () => selectSession(value.id);
    return button;
  });
  find("#sessions").replaceChildren(...buttons);
  if (!buttons.length) find("#sessions").append(element("p", { class: "no-sessions" }, "No sessions found."));
  const current = session(state.active);
  find("#session-title").textContent = titleOf(current);
  find("#session-id").textContent = titleOf(current) === current.id || current.id.startsWith("session-") ? "" : current.id;
  find("#model-name").textContent = state.model.id || "Choose model";
  document.title = `${titleOf(current)} · Julia Forever`;
}

function inline(text) {
  const fragment = document.createDocumentFragment();
  const pattern = /(`[^`\n]+`|\*\*[^*\n]+\*\*|\[[^\]\n]+\]\(https?:\/\/[^\s)]+\))/g;
  let offset = 0;
  for (const match of text.matchAll(pattern)) {
    fragment.append(text.slice(offset, match.index));
    const token = match[0];
    if (token.startsWith("`")) fragment.append(element("code", {}, token.slice(1, -1)));
    else if (token.startsWith("**")) fragment.append(element("strong", {}, token.slice(2, -2)));
    else {
      const link = /^\[([^\]]+)\]\(([^)]+)\)$/.exec(token);
      fragment.append(element("a", { href: link[2], target: "_blank", rel: "noopener noreferrer" }, link[1]));
    }
    offset = match.index + token.length;
  }
  fragment.append(text.slice(offset));
  return fragment;
}

async function copyText(text, button) {
  try { await navigator.clipboard.writeText(text); button.replaceChildren(icon("check")); notify("Copied."); }
  catch { notify("Copy is unavailable in this browser.", true); }
}

function prose(text) {
  const fragment = document.createDocumentFragment();
  const blocks = text.split(/\n\s*\n/);
  for (const block of blocks) {
    if (!block.trim()) continue;
    const lines = block.split("\n");
    const heading = /^(#{1,3})\s+(.+)$/.exec(block);
    if (heading) { fragment.append(element(`h${heading[1].length + 1}`, {}, inline(heading[2]))); continue; }
    const isList = lines.every(line => /^\s*(?:[-*]|\d+\.)\s+/.test(line));
    if (isList) { fragment.append(element(/^\s*\d/.test(lines[0]) ? "ol" : "ul", {}, ...lines.map(line => element("li", {}, inline(line.replace(/^\s*(?:[-*]|\d+\.)\s+/, "")))))); continue; }
    fragment.append(element("p", {}, inline(block)));
  }
  return fragment;
}

function content(text) {
  const body = element("div", { class: "content-body" });
  const parts = String(text).split(/```([^\n]*)\n([\s\S]*?)(?:```|$)/);
  body.append(prose(parts[0]));
  for (let index = 1; index < parts.length; index += 3) {
    const code = parts[index + 1].replace(/\n$/, "");
    const copy = element("button", { class: "copy-code", "aria-label": "Copy code" }, icon("copy"), "Copy");
    copy.onclick = () => copyText(code, copy);
    body.append(element("div", { class: "code-block" }, element("div", { class: "code-heading" }, parts[index].trim() || "code", copy), element("pre", {}, element("code", {}, code))));
    body.append(prose(parts[index + 2] ?? ""));
  }
  return body;
}

function messageCard(event, isStreaming = false) {
  const isUser = event.type === "UserMessage";
  const avatar = element("div", { class: "message-avatar", "aria-hidden": "true" }, isUser ? "Y" : element("span", {}, "jf"));
  const heading = element("div", { class: "message-heading" }, isUser ? "You" : "Julia Forever");
  if (!isUser && state.model.id) heading.append(element("span", { class: "message-meta" }, state.model.id));
  const copy = element("button", { class: "message-copy", "aria-label": isUser ? "Copy your message" : "Copy response" }, icon("copy"));
  copy.onclick = () => copyText(String(event.content), copy);
  heading.append(copy);
  const body = content(event.content);
  if (isStreaming) body.append(element("span", { class: "streaming-cursor", "aria-label": "Streaming" }));
  return element("article", { class: `message ${isUser ? "user" : "assistant"}`, "data-message-type": event.type }, avatar, element("div", { class: "message-main" }, heading, body));
}

function toolCard(event, index) {
  const labels = { ToolRequests: "Tool activity", ToolsCompleted: "Tool results", ContextChanged: "Context updated" };
  const detail = element("details", { class: "tool-message", "data-event-index": index }, element("summary", {}, icon("tool"), labels[event.type] ?? event.type, element("span", { class: "tool-count" }, "View details")), element("pre", {}, String(event.content)));
  return detail;
}

let rendered = { active: "", events: null, streaming: "" };
function renderTranscript() {
  const current = session(state.active);
  const messages = find("#messages");
  const hasMessages = current.events.length > 0 || Boolean(current.streaming);
  find("#empty-state").hidden = hasMessages;
  if (rendered.active !== state.active || rendered.events !== current.events) {
    const expanded = new Set([...messages.querySelectorAll("details[open]")].map(detail => detail.dataset.eventIndex));
    messages.replaceChildren(...current.events.map((event, index) => event.type === "UserMessage" || event.type === "FinalResponse" ? messageCard(event) : toolCard(event, index)));
    messages.querySelectorAll("details").forEach(detail => { detail.open = expanded.has(detail.dataset.eventIndex); });
    rendered = { active: state.active, events: current.events, streaming: null };
  }
  if (rendered.streaming !== current.streaming) {
    find("#streaming-message")?.remove();
    if (current.streaming) {
      const streaming = messageCard({ type: "FinalResponse", content: current.streaming }, true);
      streaming.id = "streaming-message";
      messages.append(streaming);
    }
    rendered.streaming = current.streaming;
  }
  if (state.isFollowing) transcript.scrollTop = transcript.scrollHeight;
  find("#jump-bottom").hidden = state.isFollowing || !hasMessages;
}

function renderComposer() {
  const current = session(state.active);
  const isRunning = running.has(current.status);
  find("#run-status").textContent = current.status;
  find("#run-dot").dataset.status = current.status;
  find("#send-button").disabled = !message.value.trim() || !state.connected || state.isSending;
  find("#send-button").hidden = isRunning && !message.value.trim();
  find("#stop-button").hidden = !isRunning;
  const usage = current.usage;
  find("#usage").textContent = usage && usage.input + usage.output > 0 ? `${Number(usage.input).toLocaleString()} in · ${Number(usage.output).toLocaleString()} out${usage.cached ? ` · ${Number(usage.cached).toLocaleString()} cached` : ""}` : "";
  find("#composer-context").textContent = isRunning ? "Independent tasks running" : "Julia Forever";
}

async function send(text) {
  const result = await request("/runs", { method: "POST", headers: { "Content-Type": "text/plain; charset=utf-8" }, body: text });
  if (result.session) { state.active = result.session; sessionStorage.setItem("juliaforever.session", state.active); session(result.session); }
  scheduleRender();
  return result;
}

async function submitMessage(event) {
  event?.preventDefault();
  const text = message.value.trim();
  if (!text || state.isSending || !state.connected) return;
  state.isSending = true;
  const isCommand = text.startsWith("/");
  if (!isCommand) session(state.active).status = "Scheduled";
  renderComposer();
  try {
    await send(text);
    if (message.value.trim() === text) { message.value = ""; resizeMessage(); }
    state.isFollowing = true;
    if (isCommand) await refreshSnapshot();
  } catch (error) { notify(error.message, true); }
  finally { state.isSending = false; renderComposer(); message.focus(); }
}

async function selectSession(id) {
  try { await send(`/switch ${id}`); state.active = id; state.isFollowing = true; scheduleRender(); openSidebar(false); }
  catch (error) { notify(error.message, true); }
}

async function newSession() {
  try { await send(`/new session-${crypto.randomUUID().slice(0, 8)}`); await refreshSnapshot(); state.isFollowing = true; openSidebar(false); message.focus(); }
  catch (error) { notify(error.message, true); }
}

async function stopRun() {
  session(state.active).status = "Stopping";
  scheduleRender();
  try { await send("/cancel"); }
  catch (error) { notify(error.message, true); }
}

function resizeMessage() { message.style.height = "auto"; message.style.height = `${Math.min(message.scrollHeight, 180)}px`; renderComposer(); }
function openSidebar(isOpen) {
  find("#sidebar").dataset.open = String(isOpen);
  find("#sidebar-scrim").hidden = !isOpen;
  find("#open-sidebar").setAttribute("aria-expanded", String(isOpen));
  if (isOpen) find("#new-session").focus();
}

function openDialog(dialog) {
  openSidebar(false);
  [componentsDialog, commandsDialog, modelDialog].filter(value => value !== dialog && value.open).forEach(value => value.close());
  if (!dialog.open) dialog.showModal();
}

async function openComponents() {
  openDialog(componentsDialog);
  renderComponents();
  find("#component-search").focus();
  try { acceptCatalogue(await request("/components")); }
  catch (error) { notify(error.message, true); }
}

function renderComponents() {
  find("#catalogue-total").textContent = state.components.length;
  find("#enabled-count").textContent = `${state.components.filter(value => value.enabled).length} enabled`;
  const filters = ["All", "Enabled", "Disabled"];
  find("#component-filters").replaceChildren(...filters.map(name => {
    const button = element("button", { "aria-pressed": String(state.filter === name) }, name);
    button.onclick = () => { state.filter = name; renderComponents(); };
    return button;
  }));
  const query = find("#component-search").value.toLowerCase();
  const visible = state.components.filter(value => `${value.name} ${value.id} ${value.description} ${value.category}`.toLowerCase().includes(query)).filter(value => state.filter === "All" || value.enabled === (state.filter === "Enabled"));
  const priority = new Map([["Tools", 0], ["Extensions", 1], ["Interfaces", 2], ["Observability", 3], ["Core", 4]]);
  const groups = Map.groupBy(visible.toSorted((first, second) => (priority.get(first.category) ?? 1) - (priority.get(second.category) ?? 1)), value => value.category);
  const children = [...groups].flatMap(([category, entries]) => [element("div", { class: "component-group" }, category, element("span", {}, String(entries.length))), ...entries.map(componentRow)]);
  find("#component-list").replaceChildren(...children);
  if (!visible.length) find("#component-list").append(element("div", { class: "catalogue-empty" }, query ? `No components match “${find("#component-search").value}”.` : `No ${state.filter.toLowerCase()} components.`));
}

function componentRow(value) {
  const metadata = element("details", { class: "component-details" }, element("summary", {}, "Details"), element("p", {}, `Role: ${value.id}`), element("p", {}, value.reason));
  const info = element("div", { class: "component-info" }, element("h3", { class: "component-name" }, value.name, element("span", { class: "component-id" }, value.id)), element("p", { class: "component-description" }, value.description), metadata);
  const toggle = element("button", { class: "component-switch", role: "switch", "aria-checked": String(value.enabled), "aria-label": value.name, title: value.required ? value.reason : `${value.enabled ? "Disable" : "Enable"} ${value.name}` });
  toggle.disabled = value.required;
  toggle.onclick = async () => {
    toggle.disabled = true;
    toggle.setAttribute("aria-busy", "true");
    try { acceptCatalogue(await request(`/components/${encodeURIComponent(value.id)}`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ enabled: !value.enabled }) })); notify(`${value.name} ${value.enabled ? "disabled" : "enabled"}.`); }
    catch (error) { notify(error.message, true); renderComponents(); }
    componentsDialog.querySelector(`[data-component="${CSS.escape(value.id)}"] [role=switch]`)?.focus();
  };
  const control = element("div", { class: "component-control" });
  if (value.required) control.append(element("span", { class: "required-label" }, "Required"));
  control.append(toggle);
  return element("div", { class: "component-row", "data-component": value.id, "data-enabled": String(value.enabled) }, element("div", { class: "component-emblem", "aria-hidden": "true" }, value.id.slice(0, 2)), info, control);
}

const commands = [
  ["/new", "Start a new session", "/new "], ["/switch", "Switch to a session", "/switch "], ["/fork", "Branch the current history", "/fork "], ["/resume", "Restore saved history", "/resume "],
  ["/model", "Choose a model", "/model "], ["/skills", "Select instruction resources", "/skills "], ["/agents", "Inspect running agents", "/agents"], ["/cancel", "Stop the selected run", "/cancel"],
  ["/compact", "Append a context summary", "/compact "], ["/settings", "Inspect model configuration", "/settings"], ["/help", "Show available commands", "/help"],
];

function renderCommands() {
  const query = find("#command-search").value.toLowerCase();
  const options = commands.filter(value => value.join(" ").toLowerCase().includes(query)).map(([name, description, text]) => {
    const button = element("button", { class: "command-option" }, element("code", {}, name), element("span", {}, description));
    button.onclick = () => { commandsDialog.close(); message.value = text; resizeMessage(); message.focus(); message.setSelectionRange(text.length, text.length); };
    return button;
  });
  find("#command-list").replaceChildren(...options);
  if (!options.length) find("#command-list").append(element("p", { class: "catalogue-empty" }, "No commands found."));
}

function openCommands() { find("#command-search").value = ""; renderCommands(); openDialog(commandsDialog); find("#command-search").focus(); }
function openModel() { find("#model-input").value = state.model.id || ""; find("#model-protocol").textContent = state.model.protocol ? `Protocol: ${state.model.protocol}` : ""; openDialog(modelDialog); }
async function refreshSnapshot() { acceptSnapshot(await request("/state")); }

find("#composer").onsubmit = submitMessage;
message.oninput = resizeMessage;
message.onkeydown = event => { if (event.key === "Enter" && !event.shiftKey && !event.isComposing) { event.preventDefault(); submitMessage(); } };
find("#new-session").onclick = newSession;
find("#session-search").oninput = renderSessions;
find("#stop-button").onclick = stopRun;
find("#open-sidebar").onclick = () => openSidebar(true);
find("#close-sidebar").onclick = find("#sidebar-scrim").onclick = () => openSidebar(false);
find("#components-button").onclick = find("#mobile-components").onclick = find("#empty-components").onclick = openComponents;
find("#close-components").onclick = () => componentsDialog.close();
find("#component-search").oninput = renderComponents;
find("#commands-button").onclick = find("#empty-commands").onclick = find("#composer-commands").onclick = openCommands;
find("#close-commands").onclick = () => commandsDialog.close();
find("#command-search").oninput = renderCommands;
find("#command-search").onkeydown = event => { if (["ArrowDown", "Enter"].includes(event.key)) { event.preventDefault(); find(".command-option")?.focus(); } };
find("#model-button").onclick = openModel;
find("#close-model").onclick = () => modelDialog.close();
find("#model-form").onsubmit = async event => {
  event.preventDefault();
  try { await send(`/model ${find("#model-input").value.trim()}`); await refreshSnapshot(); modelDialog.close(); notify("Model updated for new runs."); }
  catch (error) { notify(error.message, true); }
};
find("#jump-bottom").onclick = () => { state.isFollowing = true; transcript.scrollTop = transcript.scrollHeight; find("#jump-bottom").hidden = true; };
transcript.onscroll = () => { state.isFollowing = transcript.scrollHeight - transcript.scrollTop - transcript.clientHeight < 80; find("#jump-bottom").hidden = state.isFollowing; };
document.addEventListener("keydown", event => {
  if (event.key === "Escape") {
    const dialog = [componentsDialog, commandsDialog, modelDialog].find(value => value.open);
    if (dialog) { event.preventDefault(); dialog.close(); return; }
  }
  if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "k") { event.preventDefault(); openCommands(); }
  if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "n" && !event.shiftKey) { event.preventDefault(); newSession(); }
  if (event.key === "Escape" && find("#sidebar").dataset.open === "true") { openSidebar(false); find("#open-sidebar").focus(); }
});
[componentsDialog, commandsDialog, modelDialog].forEach(dialog => dialog.addEventListener("click", event => {
  const bounds = dialog.getBoundingClientRect();
  if (event.target === dialog && (event.clientX < bounds.left || event.clientX > bounds.right || event.clientY < bounds.top || event.clientY > bounds.bottom)) dialog.close();
}));
window.addEventListener("pagehide", () => { state.isClosing = true; });

async function followEvents() {
  let delay = 300;
  while (!state.isClosing) {
    try {
      const requestedCursor = state.cursor;
      const feed = await request(`/events/${requestedCursor}?wait=true`);
      feed.events.filter((event, index) => requestedCursor + index + 1 > state.cursor).forEach(accept);
      state.cursor = Math.max(state.cursor, feed.next);
      if (!state.connected) { connect(true); acceptCatalogue(await request("/components")); }
      delay = 300;
    } catch (error) {
      connect(false);
      await new Promise(resolve => setTimeout(resolve, delay));
      delay = Math.min(delay * 2, 5000);
      if (error.message.includes("cursor")) { try { acceptSnapshot(await request("/state?initial=true")); } catch {} }
    }
  }
}

async function start() {
  try { acceptSnapshot(await request("/state?initial=true")); connect(true); followEvents(); }
  catch (error) { connect(false); notify(error.message, true); setTimeout(start, 1500); }
}
start();
