import { setSesCookie } from './fp';

// Keep the link secret out of HTTP requests, access logs and referrers.
const token = document.querySelector<HTMLInputElement>('input#volunteer_token');
if (token) {
  const fragment = window.location.hash.slice(1);
  if (fragment) {
    history.replaceState(history.state, '', window.location.pathname);
    if (/^[A-Za-z0-9_-]{43}$/.test(fragment)) token.value = fragment;
  }

  if (!token.value) {
    document.getElementById('archive-link-error')?.removeAttribute('hidden');
    token.form?.querySelector('button[type="submit"]')?.setAttribute('disabled', '');
  }
}

setSesCookie(document.body.dataset.basePath || '/');
