import { setSesCookie } from './fp';
import { oncePersistedPageShown } from './utils/events';

function watchVolunteerForm(form: HTMLFormElement, button: HTMLButtonElement) {
  const label = button.textContent;
  button.setAttribute('aria-live', 'polite');
  let submitting = false;

  const password = form.querySelector<HTMLInputElement>('#volunteer_password');
  const confirmation = form.querySelector<HTMLInputElement>('#volunteer_password_confirmation');
  const clearErrors = () => {
    password?.setCustomValidity('');
    confirmation?.setCustomValidity('');
  };
  password?.addEventListener('input', clearErrors);
  confirmation?.addEventListener('input', clearErrors);
  // Password managers can replace the values without dispatching input.
  button.addEventListener('click', clearErrors);

  // Native validation runs before submit, including when the user presses Enter.
  form.addEventListener('submit', event => {
    if (event.defaultPrevented) return;
    if (submitting) {
      event.preventDefault();
      return;
    }

    // A previous server response no longer describes the new attempt.
    form.querySelector('#volunteer-error')?.remove();
    if (password && confirmation) {
      if (new TextEncoder().encode(password.value).length > 72) {
        password.setCustomValidity('Use no more than 72 bytes. Some characters take more than one byte.');
      } else if (password.value !== confirmation.value) {
        confirmation.setCustomValidity('The passwords do not match. Enter the same password in both fields.');
      }
      if (!form.reportValidity()) {
        event.preventDefault();
        return;
      }
    }

    submitting = true;
    button.textContent = 'Checking…';
    // Disabling the submitter immediately can cancel the submission in Safari.
    const frame = requestAnimationFrame(() => {
      button.disabled = true;
    });

    oncePersistedPageShown(() => {
      cancelAnimationFrame(frame);
      submitting = false;
      button.disabled = false;
      button.textContent = label;
    });
  });
}

// Keep the link secret out of HTTP requests, access logs and referrers.
const token = document.querySelector<HTMLInputElement>('input#volunteer_token');
if (token) {
  const fragment = window.location.hash.slice(1);
  if (fragment) {
    history.replaceState(history.state, '', window.location.pathname);
    if (/^[A-Za-z0-9_-]{43}$/.test(fragment)) token.value = fragment;
  }

  const button = token.form?.querySelector<HTMLButtonElement>('button[type="submit"]');
  if (!token.value) {
    document.getElementById('archive-link-error')?.removeAttribute('hidden');
    if (button) button.disabled = true;
  } else if (token.form && button) {
    watchVolunteerForm(token.form, button);
  }
}

const basePath = document.body.dataset.basePath || '/';
setSesCookie(basePath);

// Phoenix renders the saved theme before first paint. Keep this preference local
// to this host and mount, independent of the user's session or role.
const themeSwitch = document.querySelector<HTMLButtonElement>('.mf-theme');
if (themeSwitch) {
  const applyTheme = (dark: boolean) => {
    document.body.dataset.archiveTheme = dark ? 'soiree' : 'fair-flyer';
    themeSwitch.setAttribute('aria-pressed', String(dark));
    themeSwitch.title = dark ? 'Switch to Fair Flyer' : 'Switch to Soirée';
  };
  themeSwitch.hidden = false;
  themeSwitch.addEventListener('click', () => {
    const dark = document.body.dataset.archiveTheme !== 'soiree';
    applyTheme(dark);
    const secure = location.protocol === 'https:' ? '; Secure' : '';
    document.cookie = `fairbooru_theme=${dark ? 'soiree' : ''}; Path=${basePath}; Max-Age=${dark ? 31536000 : 0}; SameSite=Lax${secure}`;
  });
  window.addEventListener('pageshow', event => {
    if (event.persisted) applyTheme(document.cookie.split('; ').includes('fairbooru_theme=soiree'));
  });
}

// Enter follows the scope link natively. A switch must also respond to Space.
const scopeSwitch = document.querySelector<HTMLAnchorElement>('.mf-scope[role="switch"]');
scopeSwitch?.addEventListener('keydown', event => {
  if (event.key === ' ') {
    event.preventDefault();
    if (!event.repeat) scopeSwitch.click();
  }
});

const account = document.querySelector<HTMLDetailsElement>('.mf-account');
if (account) {
  document.addEventListener('click', event => {
    if (event.target instanceof Node && !account.contains(event.target)) account.open = false;
  });
  account.addEventListener('keydown', event => {
    if (event.key === 'Escape' && account.open) {
      account.open = false;
      account.querySelector('summary')?.focus();
    }
  });
}
