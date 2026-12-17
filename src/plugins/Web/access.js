import { forget } from './mobile.js';

export const remote = document.body.dataset.remote === 'true';

let ticket = remote ? new URLSearchParams(location.hash.slice(1)).get('access') : null;
if (ticket !== null) history.replaceState(history.state, '', location.pathname + location.search);
if (remote) window.addEventListener('hashchange', () => {
  if (new URLSearchParams(location.hash.slice(1)).has('access')) location.reload();
});

export async function claim() {
  if (ticket === null) return;
  const response = await fetch('/access', { method: 'POST', body: ticket });
  ticket = null;
  if (!response.ok) showLocked();
  else {
    await forget();
    return (await response.json()).session;
  }
}

export function showLocked() {
  delete document.body.dataset.authorized;
  document.querySelector('#access-required').hidden = false;
}

export function showAuthorized() {
  if (!remote) return;
  document.body.dataset.authorized = '';
  document.querySelector('#access-required').hidden = true;
}
