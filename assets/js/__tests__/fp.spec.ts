import { beforeEach, describe, expect, it } from 'vitest';
import { setSesCookie } from '../fp';

describe('setSesCookie', () => {
  beforeEach(() => {
    localStorage.clear();
    document.cookie = '_ses=; path=/; max-age=0';
    document.cookie = '_ses=; path=/fairbooru; max-age=0';
    window.history.replaceState({}, '', '/');
  });

  it('scopes the fingerprint cookie to the external archive path', async () => {
    localStorage.setItem('cached_ses_value', JSON.stringify('d0123456789abcd'));
    window.history.replaceState({}, '', '/fairbooru/sessions/new');

    await setSesCookie('/fairbooru');
    expect(document.cookie).toContain('_ses=d0123456789abcd');

    window.history.replaceState({}, '', '/sessions/new');
    expect(document.cookie).not.toContain('_ses=');
  });

  it('keeps the existing root cookie path by default', async () => {
    localStorage.setItem('cached_ses_value', JSON.stringify('d0123456789abcd'));

    await setSesCookie();
    window.history.replaceState({}, '', '/sessions/new');

    expect(document.cookie).toContain('_ses=d0123456789abcd');
  });
});
