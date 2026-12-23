import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import {
  cloudinaryPublicId,
  handleRemoveRequestFile,
  parseRemoveFileInput,
  signCloudinaryParams,
  type RemoveFileEnv,
} from '../src/remove_file';

const URL_OK =
  'https://res.cloudinary.com/demo/image/upload/v1797990510/rev_app/proofs/abc123.jpg';

const ENV: RemoveFileEnv = {
  FB_PROJECT_ID: 'proj',
  FB_CLIENT_EMAIL: 'sa@example.com',
  FB_PRIVATE_KEY: 'unused',
  CLOUDINARY_CLOUD_NAME: 'demo',
  CLOUDINARY_API_KEY: 'key',
  CLOUDINARY_API_SECRET: 'top-secret',
};

describe('cloudinaryPublicId', () => {
  it('drops the version and extension', () => {
    expect(cloudinaryPublicId(URL_OK, 'demo')).toBe('rev_app/proofs/abc123');
  });
  it('decodes escaped characters', () => {
    expect(
      cloudinaryPublicId('https://res.cloudinary.com/demo/image/upload/v1/a%20b/c.png', 'demo'),
    ).toBe('a b/c');
  });
  it.each([
    ['another cloud', 'https://res.cloudinary.com/other/image/upload/v1/a.jpg'],
    ['another host', 'https://evil.example/demo/image/upload/v1/a.jpg'],
    ['http', 'http://res.cloudinary.com/demo/image/upload/v1/a.jpg'],
    ['not an image', 'https://res.cloudinary.com/demo/video/upload/v1/a.mp4'],
    ['no version', 'https://res.cloudinary.com/demo/image/upload/a.jpg'],
    ['nonsense', 'nope'],
  ])('refuses %s', (_n, url) => {
    expect(cloudinaryPublicId(url, 'demo')).toBeNull();
  });
});

describe('parseRemoveFileInput', () => {
  const good = { requestId: 'r1', field: 'proofImageUrl', reason: '  Wrong photo ' };
  it('trims the reason', () => {
    expect(parseRemoveFileInput(good)).toEqual({ ...good, reason: 'Wrong photo' });
  });
  it.each([
    ['null', null],
    ['unknown field', { ...good, field: 'amountCentavos' }],
    ['path in id', { ...good, requestId: 'a/b' }],
    ['empty id', { ...good, requestId: '' }],
    ['short reason', { ...good, reason: '  abcd  ' }],
    ['long reason', { ...good, reason: 'x'.repeat(501) }],
    ['missing reason', { requestId: 'r1', field: 'proofImageUrl' }],
  ])('refuses %s', (_n, raw) => {
    expect(parseRemoveFileInput(raw)).toBeNull();
  });
});

it('signs sorted params with SHA-1', async () => {
  // Expected value computed independently with `shasum`.
  expect(
    await signCloudinaryParams({ timestamp: '1315060510', public_id: 'sample_image' }, 'abcd'),
  ).toBe('b4ad47fb4e25c7bf5f92a20089f9db59bc302313');
});

describe('handleRemoveRequestFile', () => {
  const s = (v: string) => ({ stringValue: v });
  let calls: string[];
  let commits: any[];
  let destroyBody: URLSearchParams | null;
  let role: string;
  let fields: Record<string, any> | null;
  let destroy: () => Response;
  let commitResponses: Response[];
  let lookup: () => Response;
  let sharedIn: string | null; // `collection.field` of another document using the file

  beforeEach(() => {
    calls = [];
    commits = [];
    destroyBody = null;
    role = 'admin';
    fields = { status: s('released'), releaseState: s('serverConfirmed'), proofImageUrl: s(URL_OK) };
    destroy = () => new Response('{"result":"ok"}');
    commitResponses = [];
    lookup = () => new Response(JSON.stringify({ secure_url: URL_OK }));
    sharedIn = null;
    vi.spyOn(console, 'error').mockImplementation(() => {});
    vi.stubGlobal('fetch', async (input: string, init?: RequestInit) => {
      const url = String(input);
      if (url.includes('/documents/users/')) {
        calls.push('role');
        return new Response(
          JSON.stringify({ fields: { role: s(role), displayName: s('Ana Admin') } }),
        );
      }
      if (url.endsWith('/documents:commit')) {
        calls.push('commit');
        commits.push(JSON.parse(init!.body as string));
        return commitResponses.shift() ?? new Response('{}');
      }
      if (url.includes('/documents/requests/')) {
        calls.push('read');
        return fields
          ? new Response(JSON.stringify({ fields, updateTime: 'T1' }))
          : new Response('{}', { status: 404 });
      }
      if (url === 'https://api.cloudinary.com/v1_1/demo/resources/image/upload/rev_app/proofs/abc123') {
        calls.push('lookup');
        return lookup();
      }
      if (url.endsWith('/documents:runQuery')) {
        calls.push('query');
        const q = JSON.parse(init!.body as string).structuredQuery;
        expect(q.where.fieldFilter.value).toEqual(s(URL_OK));
        const key = `${q.from[0].collectionId}.${q.where.fieldFilter.field.fieldPath}`;
        // The request itself always matches its own query.
        const own = key === 'requests.proofImageUrl' ? [{ document: { name: 'x/requests/r1' } }] : [{}];
        return new Response(JSON.stringify(
          key === sharedIn ? [...own, { document: { name: 'x/other/r2' } }] : own));
      }
      if (url === 'https://api.cloudinary.com/v1_1/demo/image/destroy') {
        calls.push('destroy');
        destroyBody = new URLSearchParams(init!.body as any);
        return destroy();
      }
      throw new Error('unexpected fetch');
    });
  });

  afterEach(() => {
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
  });

  interface RunOptions {
    body?: unknown;
    auth?: string | null;
    uid?: string | null;
    env?: RemoveFileEnv;
    method?: string;
  }

  const run = (opts: RunOptions = {}) => {
    const headers: Record<string, string> = {};
    if (opts.auth !== null) headers.authorization = opts.auth ?? 'Bearer t';
    const method = opts.method ?? 'POST';
    const body = opts.body ?? { requestId: 'r1', field: 'proofImageUrl', reason: 'Wrong photo' };
    return handleRemoveRequestFile(
      new Request('https://relay.example/admin/remove-request-file', {
        method,
        headers,
        body: method === 'GET' ? undefined : JSON.stringify(body),
      }),
      opts.env ?? ENV,
      async () => (opts.uid === undefined ? 'admin1' : opts.uid),
      async () => 'sa-token',
    );
  };

  const trail = (state: string) => ({
    removedFiles: { mapValue: { fields: { proofImageUrl: { mapValue: { fields: {
      state: s(state),
      reason: s('First reason'),
      removedByUid: s('admin0'),
      removedByName: s('First Admin'),
    } } } } } },
  });

  it('records the trail, destroys the file, then clears the link', async () => {
    const res = await run();
    expect(res.status).toBe(200);
    expect(calls).toEqual([
      'role', 'read', 'lookup', ...Array(5).fill('query'), 'commit', 'destroy', 'commit',
    ]);

    const first = commits[0].writes[0];
    expect(first.currentDocument).toEqual({ updateTime: 'T1' });
    expect(first.updateMask.fieldPaths).toEqual(['removedFiles.proofImageUrl']);
    expect(
      first.update.fields.removedFiles.mapValue.fields.proofImageUrl.mapValue.fields,
    ).toEqual({
      state: s('pending'),
      reason: s('Wrong photo'),
      removedByUid: s('admin1'),
      removedByName: s('Ana Admin'),
    });

    const [update, history] = commits[1].writes;
    expect(update.updateMask.fieldPaths).toEqual([
      'proofImageUrl',
      'removedFiles.proofImageUrl.state',
    ]);
    expect(update.update.fields.proofImageUrl).toEqual(s(''));
    expect(history.update.name).toMatch(/requests\/r1\/history\/fileRemoved-proofImageUrl$/);
    expect(history.update.fields).toMatchObject({
      event: s('fileRemoved'),
      actorUid: s('admin1'),
      note: s('Wrong photo'),
      from: s('released'),
      to: s('released'),
      field: s('proofImageUrl'),
    });
    expect(JSON.stringify(commits)).not.toContain('res.cloudinary.com');
  });

  it('sends a signed, invalidating destroy without the secret', async () => {
    await run();
    expect(destroyBody!.get('public_id')).toBe('rev_app/proofs/abc123');
    expect(destroyBody!.get('invalidate')).toBe('true');
    expect(destroyBody!.get('signature')).toMatch(/^[0-9a-f]{40}$/);
    expect(destroyBody!.toString()).not.toContain('top-secret');
  });

  it.each<[string, RunOptions, number]>([
    ['no token', { auth: null }, 401],
    ['bad token', { uid: null }, 401],
    ['bad input', { body: { requestId: 'r1' } }, 400],
    ['wrong method', { method: 'GET' }, 405],
    ['a missing secret', { env: { ...ENV, CLOUDINARY_API_SECRET: '' } }, 500],
  ])('refuses %s before touching anything', async (_n, opts, status) => {
    expect((await run(opts)).status).toBe(status);
    expect(calls).toEqual([]);
  });

  it('refuses a non-admin before reading the request', async () => {
    role = 'ceo';
    expect((await run()).status).toBe(403);
    expect(calls).toEqual(['role']);
  });

  it.each<[string, () => void, number]>([
    ['a missing request', () => { fields = null; }, 404],
    ['a request without that file', () => { fields!.proofImageUrl = s(''); }, 404],
    ['an unsynced release', () => { fields!.releaseState = s('localPending'); }, 409],
    ['a waiting upload', () => { fields!.pendingImageRef = s('local-1'); }, 409],
    ['a file outside our cloud', () => { fields!.proofImageUrl = s('https://x.example/a.jpg'); }, 409],
  ])('refuses %s and deletes nothing', async (_n, arrange, status) => {
    arrange();
    expect((await run()).status).toBe(status);
    expect(calls).toEqual(['role', 'read']);
  });

  it.each([
    'requests.proofImageUrl',
    'requests.releaseProofUrl',
    'requests.releaseSignatureUrl',
    'fundAudits.proofImageUrl',
    'users.photoUrl',
  ])('refuses a file also used by another %s', async (where) => {
    sharedIn = where;
    const res = await run();
    expect(res.status).toBe(409);
    await expect(res.json()).resolves.toEqual({ error: 'shared_file' });
    expect(calls).not.toContain('commit');
    expect(calls).not.toContain('destroy');
  });

  it('refuses a file used twice in the same request', async () => {
    fields!.releaseProofUrl = s(URL_OK);
    expect((await run()).status).toBe(409);
    expect(calls).not.toContain('destroy');
  });

  it('refuses a reworded link, which would hide who else uses the file', async () => {
    fields!.proofImageUrl = s(URL_OK.replace('v1797990510', 'v1'));
    expect((await run()).status).toBe(409);
    expect(calls).toEqual(['role', 'read', 'lookup']);
  });

  it('deletes nothing when Cloudinary cannot confirm the file', async () => {
    lookup = () => new Response('{}', { status: 500 });
    expect((await run()).status).toBe(502);
    expect(calls).toEqual(['role', 'read', 'lookup']);
  });

  it('deletes nothing when the request changed meanwhile', async () => {
    commitResponses = [
      new Response('{"error":{"status":"FAILED_PRECONDITION"}}', { status: 400 }),
    ];
    expect((await run()).status).toBe(409);
    expect(calls).not.toContain('destroy');
  });

  it.each<[string, () => Response]>([
    ['an error status', () => new Response('{}', { status: 500 })],
    ['an error result', () => new Response('{"result":"error"}')],
    ['a network failure', () => { throw new Error('network'); }],
  ])('keeps the link when Cloudinary returns %s', async (_n, bad) => {
    destroy = bad;
    expect((await run()).status).toBe(502);
    expect(commits).toHaveLength(1);
  });

  it('reports failure when the link could not be cleared', async () => {
    commitResponses = [new Response('{}'), new Response('{}', { status: 503 })];
    expect((await run()).status).toBe(500);
  });

  it('a retry finishes with the original reason and admin', async () => {
    Object.assign(fields!, trail('pending'));
    lookup = () => new Response('{}', { status: 404 });
    destroy = () => new Response('{"result":"not found"}');
    const res = await run({
      body: { requestId: 'r1', field: 'proofImageUrl', reason: 'Other reason' },
    });
    expect(res.status).toBe(200);
    expect(calls).toEqual(['role', 'read', 'lookup', 'destroy', 'commit']);
    expect(commits[0].writes[1].update.fields).toMatchObject({
      actorUid: s('admin0'),
      note: s('First reason'),
    });
  });

  it('repeating a finished removal changes nothing', async () => {
    Object.assign(fields!, trail('removed'), { proofImageUrl: s('') });
    expect((await run()).status).toBe(200);
    expect(calls).toEqual(['role', 'read']);
  });
});
