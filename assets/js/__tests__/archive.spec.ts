import { fireEvent, waitFor } from '@testing-library/dom';
import { vi } from 'vitest';

vi.mock('../fp', () => ({ setSesCookie: vi.fn() }));

describe('Fairbooru volunteer links', () => {
  let form: HTMLFormElement;
  let button: HTMLButtonElement;
  let token: HTMLInputElement;
  let password: HTMLInputElement;
  let confirmation: HTMLInputElement;

  beforeEach(() => {
    vi.resetModules();
    document.body.innerHTML = `
      <form>
        <input type="hidden" id="volunteer_token">
        <p id="archive-link-error" hidden></p>
        <input type="password" id="volunteer_password" required minlength="12" maxlength="72">
        <input type="password" id="volunteer_password_confirmation" required minlength="12" maxlength="72">
        <button type="submit">Accept invitation</button>
      </form>`;
    form = document.forms[0];
    button = form.querySelector('button')!;
    token = form.querySelector('#volunteer_token')!;
    password = form.querySelector('#volunteer_password')!;
    confirmation = form.querySelector('#volunteer_password_confirmation')!;
  });

  afterEach(() => {
    document.body.innerHTML = '';
    history.replaceState(null, '', '/');
  });

  it('moves the invitation secret into the form without submitting it or retaining it in the URL', async () => {
    const secret = 'a'.repeat(43);
    history.replaceState(null, '', `/archive/invitations/accept#${secret}`);
    await vi.importActual('../archive');
    expect(window.location.pathname).toBe('/archive/invitations/accept');
    expect(window.location.hash).toBe('');
    expect(token.value).toBe(secret);
    expect(button.disabled).toBe(false);
  });

  it('disables the form when the link is incomplete', async () => {
    history.replaceState(null, '', '/password/reset#partial');
    await vi.importActual('../archive');
    expect(token.value).toBe('');
    expect(button.disabled).toBe(true);
    expect(document.getElementById('archive-link-error')?.hidden).toBe(false);
  });

  it('reports a mismatch immediately and clears it when either password changes', async () => {
    token.value = 'a'.repeat(43);
    form.insertAdjacentHTML('afterbegin', '<p id="volunteer-error" role="alert">Previous error</p>');
    await vi.importActual('../archive');
    expect(form.querySelector('#volunteer-error')).not.toBeNull();
    password.value = 'test-password';
    confirmation.value = 'other-password';
    const report = vi.spyOn(form, 'reportValidity');

    for (const field of [password, confirmation]) {
      expect(fireEvent.submit(form)).toBe(false);
      expect(form.querySelector('#volunteer-error')).toBeNull();
      expect(confirmation.validationMessage).toContain('passwords do not match');
      expect(button.textContent).toBe('Accept invitation');
      expect(button.disabled).toBe(false);
      fireEvent.input(field);
      expect(confirmation.validity.valid).toBe(true);
    }
    expect(report).toHaveBeenCalledTimes(2);
  });

  it('blocks over 72 UTF-8 bytes and accepts a password manager correction without an input event', async () => {
    token.value = 'a'.repeat(43);
    await vi.importActual('../archive');
    password.value = confirmation.value = `${'é'.repeat(36)}a`;
    expect(fireEvent.submit(form)).toBe(false);
    expect(password.validationMessage).toContain('72 bytes');
    expect(button.disabled).toBe(false);

    password.value = confirmation.value = 'é'.repeat(36);
    // Observe the submit event after browser validation without navigating.
    const submit = vi.fn((event: Event) => event.preventDefault());
    form.addEventListener('submit', submit);
    fireEvent.click(button);
    expect(submit).toHaveBeenCalledOnce();
    expect(button.textContent).toBe('Checking…');
    fireEvent(window, new PageTransitionEvent('pageshow', { persisted: true }));
  });

  it.each([
    ['/invitations/accept', 'Accept invitation'],
    ['/password/reset', 'Save password'],
  ])('shows progress only after validation and restores %s on back navigation', async (path, label) => {
    // A validation retry already has its token in the form and no URL fragment.
    history.replaceState(null, '', path);
    token.value = 'a'.repeat(43);
    button.textContent = label;
    await vi.importActual('../archive');

    fireEvent.click(button);
    expect(button.textContent).toBe(label);
    expect(button.disabled).toBe(false);

    password.value = confirmation.value = 'test-password';
    expect(fireEvent.submit(form)).toBe(true);
    expect(button.getAttribute('aria-live')).toBe('polite');
    expect(button.textContent).toBe('Checking…');
    expect(fireEvent.submit(form)).toBe(false);
    await waitFor(() => expect(button.disabled).toBe(true));

    fireEvent(window, new PageTransitionEvent('pageshow', { persisted: true }));
    expect(button.disabled).toBe(false);
    expect(button.textContent).toBe(label);
    expect(token.value).toBe('a'.repeat(43));
    expect(fireEvent.submit(form)).toBe(true);
    fireEvent(window, new PageTransitionEvent('pageshow', { persisted: true }));
  });
});

describe('Mare Fair appearance', () => {
  beforeEach(() => {
    vi.resetModules();
    history.replaceState(null, '', '/fairbooru/images');
    document.body.dataset.basePath = '/fairbooru';
    document.body.dataset.archiveTheme = 'fair-flyer';
    document.body.innerHTML = `
      <button class="mf-theme" aria-pressed="false" hidden></button>
      <a href="?scope=all" class="mf-scope" role="switch" aria-checked="false">Include private</a>
      <details class="mf-account"><summary>Account</summary><button>Sign out</button></details>`;
  });

  afterEach(() => {
    document.cookie = 'fairbooru_theme=; Path=/fairbooru; Max-Age=0';
    history.replaceState(null, '', '/');
    delete document.body.dataset.basePath;
    delete document.body.dataset.archiveTheme;
    document.body.innerHTML = '';
  });

  it('switches in place and remembers Soirée only within the archive mount', async () => {
    await vi.importActual('../archive');
    const button = document.querySelector<HTMLButtonElement>('.mf-theme')!;
    expect(button.hidden).toBe(false);
    button.click();
    expect(document.body.dataset.archiveTheme).toBe('soiree');
    expect(button.getAttribute('aria-pressed')).toBe('true');
    expect(button.title).toBe('Switch to Fair Flyer');
    expect(document.cookie).toContain('fairbooru_theme=soiree');
    history.replaceState(null, '', '/');
    expect(document.cookie).not.toContain('fairbooru_theme');
    history.replaceState(null, '', '/fairbooru/images');
    button.click();
    expect(document.cookie).not.toContain('fairbooru_theme');
    expect(document.body.dataset.archiveTheme).toBe('fair-flyer');
    expect(button.getAttribute('aria-pressed')).toBe('false');
  });

  it('activates the scope link once for Space and leaves Enter to the browser', async () => {
    await vi.importActual('../archive');
    const scope = document.querySelector<HTMLAnchorElement>('.mf-scope')!;
    const clicked = vi.fn((event: Event) => event.preventDefault());
    scope.addEventListener('click', clicked);
    expect(fireEvent.keyDown(scope, { key: ' ' })).toBe(false);
    expect(fireEvent.keyDown(scope, { key: ' ', repeat: true })).toBe(false);
    expect(fireEvent.keyDown(scope, { key: 'Enter' })).toBe(true);
    expect(clicked).toHaveBeenCalledTimes(1);
  });

  it('closes the account menu on Escape and outside clicks', async () => {
    await vi.importActual('../archive');
    const menu = document.querySelector('details')!;
    menu.open = true;
    fireEvent.keyDown(menu, { key: 'Escape' });
    expect(menu.open).toBe(false);
    expect(document.activeElement).toBe(menu.querySelector('summary'));
    menu.open = true;
    fireEvent.click(document.body);
    expect(menu.open).toBe(false);
  });
});
