export interface Batch {
  id: number | string;
  tag: string;
  rating: string;
  items: Item[];
}

export interface Item {
  id: number;
  digest: string;
  name: string;
  rating: string;
  status: 'pending' | 'conflict' | 'duplicate' | 'processing' | 'ready' | 'failed' | 'tagged';
  image_id: number | null;
  conflict_id: number | null;
  choice: 'new' | 'replace' | null;
  target_id: number | null;
  replaceable: boolean;
  can_tag: boolean;
  public: boolean;
  error: string | null;
}

export class BatchError extends Error {
  constructor(
    message: string,
    readonly status: number,
  ) {
    super(message);
  }
}

// Only rate-limited requests are safe to repeat here. An interrupted write may have succeeded.
export async function request<T>(url: string, body?: FormData | string, retries = 2): Promise<T> {
  const headers = new Headers({ Accept: 'application/json' });
  if (body !== undefined) {
    const token = document.querySelector<HTMLMetaElement>('meta[name="csrf-token"]')?.content;
    if (!token) throw new Error('Refresh this page to start a secure upload.');
    headers.set('x-csrf-token', token);
    if (typeof body === 'string') headers.set('Content-Type', 'application/json');
  }
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), body instanceof FormData ? 180000 : 30000);
  try {
    const response = await fetch(url, {
      method: body === undefined ? 'GET' : 'POST',
      headers,
      body,
      mode: 'same-origin',
      redirect: 'error',
      cache: 'no-store',
      signal: controller.signal,
    });
    if (response.status === 429 && retries > 0) {
      await new Promise(resolve => setTimeout(resolve, 5000));
      return request<T>(url, body, retries - 1);
    }
    if (!response.ok) {
      const result = await response.json().catch(() => null);
      const fallback =
        response.status === 429 ? 'Please wait a moment before trying again.' : 'Check your sign-in and try again.';
      throw new BatchError(result?.error || fallback, response.status);
    }
    return await response.json();
  } finally {
    clearTimeout(timer);
  }
}
