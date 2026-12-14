import { vi } from 'vitest';

vi.mock('../fp', () => ({ setSesCookie: vi.fn() }));

describe('Fairbooru volunteer links', () => {
  beforeEach(() => {
    vi.resetModules();
    document.body.innerHTML =
      '<form><input type="hidden" id="volunteer_token"><p id="archive-link-error" hidden></p><button type="submit"></button></form>';
  });

  afterEach(() => {
    document.body.innerHTML = '';
    history.replaceState(null, '', '/');
  });

  it('moves the invitation secret into the form without submitting it or retaining it in the URL', async () => {
    const token = 'a'.repeat(43);
    history.replaceState(null, '', `/archive/invitations/accept#${token}`);
    await import('../archive');
    expect(window.location.pathname).toBe('/archive/invitations/accept');
    expect(window.location.hash).toBe('');
    expect(document.querySelector('input')?.value).toBe(token);
    expect(document.querySelector('button')?.disabled).toBe(false);
  });

  it('disables the form when the link is incomplete', async () => {
    history.replaceState(null, '', '/password/reset#partial');
    await import('../archive');
    expect(document.querySelector('input')?.value).toBe('');
    expect(document.querySelector('button')?.disabled).toBe(true);
    expect(document.getElementById('archive-link-error')?.hidden).toBe(false);
  });
});
