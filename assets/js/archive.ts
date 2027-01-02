import { setSesCookie } from './fp';
import { oncePersistedPageShown } from './utils/events';
import { startBulk } from './archive-bulk';
import { startDeveloper } from './archive-developer';

const portal = document.querySelector<HTMLElement>('.mf-portal');
if (portal) startDeveloper(portal);

function watchForm(form: HTMLFormElement, button: HTMLButtonElement, pending: string) {
  const label = Array.from(button.childNodes);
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
    button.textContent = pending;
    // Disabling the submitter immediately can cancel the submission in Safari.
    const frame = requestAnimationFrame(() => {
      button.disabled = true;
    });

    oncePersistedPageShown(() => {
      cancelAnimationFrame(frame);
      submitting = false;
      button.disabled = false;
      button.replaceChildren(...label);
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
    watchForm(token.form, button, 'Checking…');
  }
}

setSesCookie(document.body.dataset.basePath || '/');

const bulk = document.querySelector<HTMLElement>('.mf-bulk');
if (bulk) startBulk(bulk);

const postLink = document.querySelector<HTMLInputElement>('.mf-upload input[type="url"]');
const tagInput = document.querySelector<HTMLTextAreaElement>('.mf-import-review textarea[name="import[tag_input]"]');
const chips = document.querySelector<HTMLElement>('.mf-import-tags');
const file = document.querySelector<HTMLInputElement>('.mf-upload input[type="file"]');
for (const field of [postLink, tagInput, file]) {
  const button = field?.form?.querySelector<HTMLButtonElement>('button[type="submit"]');
  if (field?.form && button && !button.disabled) {
    watchForm(field.form, button, field === postLink ? 'Fetching artwork…' : 'Submitting…');
  }
}

// A previous selection or a restored page must never carry consent forward.
const choices = document.querySelector('.mf-choices');
const privateOption = choices?.querySelector<HTMLInputElement>('input[value="private"]');
const publicOption = choices?.querySelector<HTMLInputElement>('input[value="public"]');
const action = document.querySelector<HTMLSelectElement>('#change_action');
const confirmation = document.querySelector<HTMLInputElement>(
  '.mf-consent input[type="checkbox"], .mf-confirm-action input[type="checkbox"]',
);
if (confirmation) {
  const update = () => {
    const publishing = publicOption?.checked || action?.value === 'publish';
    confirmation.checked = false;
    confirmation.required = publishing;
    if (action && confirmation.parentElement) confirmation.parentElement.hidden = !publishing;
  };
  const reset = () => {
    if (privateOption) privateOption.checked = true;
    update();
  };
  reset();
  choices?.addEventListener('change', event => {
    if (event.target === privateOption || event.target === publicOption) update();
  });
  action?.addEventListener('change', update);
  // A replacement file, a different image ID or revised public details need fresh consent.
  file?.addEventListener('change', update);
  confirmation.form?.addEventListener('input', event => {
    const target = event.target;
    if (
      target instanceof HTMLTextAreaElement ||
      (target instanceof HTMLInputElement && ['text', 'number'].includes(target.type))
    ) {
      update();
    }
  });
  window.addEventListener('pageshow', event => {
    if (event.persisted) reset();
  });
}

// Preserve the server's tag colors while the reviewed list is edited.
if (tagInput && chips) {
  const categories = new Map(
    Array.from(chips.querySelectorAll<HTMLElement>('.mf-tag'), chip => [
      chip.textContent.trim(),
      chip.dataset.tagCategory,
    ]),
  );
  tagInput.addEventListener('input', () => {
    const names = new Set(
      tagInput.value
        .split(',', 6000)
        .map(s => s.trim().toLowerCase())
        .filter(Boolean),
    );
    const preview = document.createDocumentFragment();
    for (const name of names) {
      const chip = document.createElement('span');
      chip.className = 'mf-tag';
      let category = categories.get(name) ?? 'general';
      if (name.startsWith('artist:')) category = 'origin';
      if (name.startsWith('oc:')) category = 'oc';
      chip.dataset.tagCategory = category;
      const label = document.createElement('span');
      label.textContent = name;
      chip.append(label);
      preview.append(chip);
    }
    chips.replaceChildren(preview);
  });
}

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
