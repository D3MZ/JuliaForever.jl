export const paired = document.body.dataset.paired === 'true';

let socket, heartbeat, retry;
let ticket = paired ? new URLSearchParams(location.hash.slice(1)).get('pair') : null;
if (ticket !== null) history.replaceState(null, '', location.pathname);

export async function claim(request) {
  if (ticket === null) return;
  try {
    await request('/pair', { method: 'POST', body: ticket }, '');
    ticket = null;
  } catch (error) {
    if (error.status === 401) ticket = null;
    throw error;
  }
}

export function leavePresence() {
  clearInterval(heartbeat);
  clearTimeout(retry);
  if (socket) { socket.onclose = null; socket.close(); socket = null; }
}

export function joinPresence() {
  if (!paired || socket) return;
  const path = new URL('/presence', location.href);
  path.protocol = location.protocol === 'https:' ? 'wss:' : 'ws:';
  socket = new WebSocket(path);
  socket.onmessage = ({ data }) => {
    const { interval } = JSON.parse(data);
    clearInterval(heartbeat);
    heartbeat = setInterval(() => { if (socket?.readyState === WebSocket.OPEN) socket.send('1'); }, interval * 1000);
  };
  socket.onclose = () => {
    leavePresence();
    retry = setTimeout(joinPresence, 1500);
  };
}

function avatar(device, name) {
  const badge = document.createElement('span');
  badge.className = 'pair-avatar';
  badge.dataset.device = device;
  badge.title = name;
  badge.textContent = device[0];
  badge.ariaHidden = 'true';
  return badge;
}

export function showAccess({ access, devices, terminal }) {
  if (!paired) return;
  document.body.dataset.access = access;
  document.querySelector('#pair-required').hidden = true;
  document.querySelector('#pair-role').hidden = access !== 'watch';
  const people = document.querySelector('#pair-presence');
  const badges = devices.map(({ device, id }) => avatar(device, `${device} ${id}`));
  if (terminal) badges.unshift(avatar('Terminal', 'Terminal'));
  people.replaceChildren(...badges);
  people.setAttribute('role', 'img');
  people.setAttribute('aria-label', badges.map(badge => badge.title).join(', '));
  people.hidden = !badges.length;
}

export function showLocked(message) {
  delete document.body.dataset.access;
  leavePresence();
  document.querySelectorAll('dialog[open]').forEach(dialog => dialog.close());
  document.querySelector('#messages').replaceChildren();
  document.querySelector('#stream-text').replaceChildren();
  document.querySelector('#screen-panels').replaceChildren();
  document.querySelector('#pair-message').textContent = message;
  document.querySelector('#pair-required').hidden = false;
  document.title = 'Pair this browser';
}
