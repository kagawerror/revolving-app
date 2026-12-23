// Admin-only permanent removal of one file attached to a request.
//
// Firestore and Cloudinary cannot share a transaction, so the trail is written
// as `pending` BEFORE the file is destroyed. A failure part-way leaves the link
// and the pending trail in place, and the same call finishes the job on retry.
//
// NEVER log the file URL, the reason, any token, or any secret.

import {
  type AdminEnv,
  type IdTokenVerifier,
  type SaTokenMinter,
  authenticateCaller,
  errResp,
  fetchCallerDoc,
  json,
  mintSaAccessToken,
  parseFirestoreRole,
  verifyIdToken,
} from './admin';

export interface RemoveFileEnv extends AdminEnv {
  CLOUDINARY_CLOUD_NAME: string;
  CLOUDINARY_API_KEY: string;
  CLOUDINARY_API_SECRET: string;
}

const REMOVABLE_FIELDS = ['proofImageUrl', 'releaseProofUrl', 'releaseSignatureUrl'];
const MIN_REASON_LENGTH = 5;
const MAX_REASON_LENGTH = 500;

export interface RemoveFileInput {
  requestId: string;
  field: string;
  reason: string;
}

/** Validate the request body. Returns the typed input or `null` (=> 400). */
export function parseRemoveFileInput(raw: unknown): RemoveFileInput | null {
  if (!raw || typeof raw !== 'object') return null;
  const { requestId, field, reason } = raw as Record<string, unknown>;
  if (typeof requestId !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(requestId)) return null;
  if (typeof field !== 'string' || !REMOVABLE_FIELDS.includes(field)) return null;
  if (typeof reason !== 'string') return null;
  const trimmed = reason.trim();
  if (trimmed.length < MIN_REASON_LENGTH || trimmed.length > MAX_REASON_LENGTH) return null;
  return { requestId, field, reason: trimmed };
}

/**
 * The Cloudinary public id of an image the app uploaded, or `null` when [url]
 * is not an image in [cloudName].
 */
export function cloudinaryPublicId(url: string, cloudName: string): string | null {
  try {
    const { protocol, host, pathname } = new URL(url);
    const prefix = `/${cloudName}/image/upload/`;
    if (protocol !== 'https:' || host !== 'res.cloudinary.com') return null;
    if (!pathname.startsWith(prefix)) return null;
    const m = /^v\d+\/(.+)\.[A-Za-z0-9]+$/.exec(pathname.slice(prefix.length));
    return m ? decodeURIComponent(m[1]) : null;
  } catch {
    return null;
  }
}

/** Cloudinary request signature: SHA-1 of the sorted params plus the secret. */
export async function signCloudinaryParams(
  params: Record<string, string>,
  secret: string,
): Promise<string> {
  const payload = Object.keys(params)
    .sort()
    .map((k) => `${k}=${params[k]}`)
    .join('&');
  const digest = await crypto.subtle.digest('SHA-1', new TextEncoder().encode(payload + secret));
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, '0')).join('');
}

/**
 * The address Cloudinary itself gives an image, `null` if the image is already
 * gone. Throws if Cloudinary cannot say.
 */
async function canonicalUrl(env: RemoveFileEnv, publicId: string): Promise<string | null> {
  const path = publicId.split('/').map(encodeURIComponent).join('/');
  const resp = await fetch(
    `https://api.cloudinary.com/v1_1/${env.CLOUDINARY_CLOUD_NAME}/resources/image/upload/${path}`,
    {
      headers: {
        Authorization: `Basic ${btoa(`${env.CLOUDINARY_API_KEY}:${env.CLOUDINARY_API_SECRET}`)}`,
      },
    },
  );
  if (resp.status === 404) return null;
  if (!resp.ok) throw new Error('lookup_failed');
  return ((await resp.json()) as { secure_url: string }).secure_url;
}

/** Destroys the image. "Not found" is success, so a retry can finish. */
async function destroyImage(env: RemoveFileEnv, publicId: string): Promise<boolean> {
  const params = {
    invalidate: 'true',
    public_id: publicId,
    timestamp: String(Math.floor(Date.now() / 1000)),
  };
  const signature = await signCloudinaryParams(params, env.CLOUDINARY_API_SECRET);
  const resp = await fetch(
    `https://api.cloudinary.com/v1_1/${env.CLOUDINARY_CLOUD_NAME}/image/destroy`,
    {
      method: 'POST',
      body: new URLSearchParams({ ...params, api_key: env.CLOUDINARY_API_KEY, signature }),
    },
  );
  if (!resp.ok) return false;
  const { result } = (await resp.json()) as { result?: string };
  return result === 'ok' || result === 'not found';
}

// ---------------------------------------------------------------------------
// Firestore REST
// ---------------------------------------------------------------------------

interface FsValue {
  stringValue?: string;
  mapValue?: { fields?: FsFields };
}
type FsFields = Record<string, FsValue>;

const str = (v: string): FsValue => ({ stringValue: v });
const map = (fields: FsFields): FsValue => ({ mapValue: { fields } });

async function commit(env: AdminEnv, accessToken: string, writes: unknown[]): Promise<Response> {
  return fetch(
    `https://firestore.googleapis.com/v1/projects/${env.FB_PROJECT_ID}/databases/(default)/documents:commit`,
    {
      method: 'POST',
      headers: { Authorization: `Bearer ${accessToken}`, 'content-type': 'application/json' },
      body: JSON.stringify({ writes }),
    },
  );
}

/** Every place the app stores the URL of an uploaded image. */
const IMAGE_FIELDS = [
  ...REMOVABLE_FIELDS.map((field) => ['requests', field]),
  ['fundAudits', 'proofImageUrl'],
  ['users', 'photoUrl'],
];

/** Whether any document other than [requestId] uses [url]. Throws on failure. */
async function isUsedElsewhere(
  env: AdminEnv,
  accessToken: string,
  url: string,
  requestId: string,
): Promise<boolean> {
  const found = await Promise.all(
    IMAGE_FIELDS.map(async ([collectionId, fieldPath]) => {
      const resp = await fetch(
        `https://firestore.googleapis.com/v1/projects/${env.FB_PROJECT_ID}/databases/(default)/documents:runQuery`,
        {
          method: 'POST',
          headers: { Authorization: `Bearer ${accessToken}`, 'content-type': 'application/json' },
          body: JSON.stringify({
            structuredQuery: {
              from: [{ collectionId }],
              where: { fieldFilter: { field: { fieldPath }, op: 'EQUAL', value: str(url) } },
              limit: 2, // the request itself, and one other
            },
          }),
        },
      );
      if (!resp.ok) throw new Error('query_failed');
      const rows = (await resp.json()) as { document?: { name: string } }[];
      return rows.some((r) => r.document && !r.document.name.endsWith(`/requests/${requestId}`));
    }),
  );
  return found.includes(true);
}

// ---------------------------------------------------------------------------
// Route handler
// ---------------------------------------------------------------------------

/**
 * Handle `POST /admin/remove-request-file`. `verify` and `mintToken` are test
 * seams, as in `handleSetPassword`; production always uses the defaults.
 */
export async function handleRemoveRequestFile(
  req: Request,
  env: RemoveFileEnv,
  verify: IdTokenVerifier = verifyIdToken,
  mintToken: SaTokenMinter = mintSaAccessToken,
): Promise<Response> {
  if (req.method !== 'POST') return new Response('Method not allowed', { status: 405 });

  const callerUid = await authenticateCaller(req, env, verify);
  if (callerUid instanceof Response) return callerUid;

  if (!env.CLOUDINARY_CLOUD_NAME || !env.CLOUDINARY_API_KEY || !env.CLOUDINARY_API_SECRET) {
    console.error('remove_file_misconfigured');
    return errResp(500, 'server_error');
  }

  const input = parseRemoveFileInput(await req.json().catch(() => null));
  if (!input) return errResp(400, 'bad_input');

  try {
    return await removeFile(env, input, callerUid, mintToken);
  } catch (e) {
    console.error('remove_file_exception', (e as Error)?.name ?? 'error');
    return errResp(500, 'server_error');
  }
}

async function removeFile(
  env: RemoveFileEnv,
  { requestId, field, reason }: RemoveFileInput,
  callerUid: string,
  mintToken: SaTokenMinter,
): Promise<Response> {
  const accessToken = await mintToken(env);
  if (!accessToken) return errResp(500, 'server_error');

  const caller = await fetchCallerDoc(env, accessToken, callerUid);
  if (parseFirestoreRole(caller) !== 'admin') {
    console.error('forbidden_non_admin', callerUid);
    return errResp(403, 'forbidden');
  }

  const docName = `projects/${env.FB_PROJECT_ID}/databases/(default)/documents/requests/${requestId}`;
  const read = await fetch(`https://firestore.googleapis.com/v1/${docName}`, {
    headers: { Authorization: `Bearer ${accessToken}` },
  });
  if (read.status === 404) return errResp(404, 'not_found');
  if (!read.ok) return errResp(500, 'server_error');
  const doc = (await read.json()) as { fields?: FsFields; updateTime: string };
  const fields = doc.fields ?? {};
  const text = (name: string) => fields[name]?.stringValue ?? '';

  const existing = fields.removedFiles?.mapValue?.fields?.[field]?.mapValue?.fields;
  if (existing?.state?.stringValue === 'removed') return json(200, { ok: true });

  const url = text(field);
  if (!url) return errResp(404, 'not_found');
  if (text('releaseState') === 'localPending' || text('pendingImageRef')) {
    return errResp(409, 'not_synced');
  }
  const publicId = cloudinaryPublicId(url, env.CLOUDINARY_CLOUD_NAME);
  if (!publicId) return errResp(409, 'unsupported_file');

  // A request can be made to point at another record's file. Deleting it here
  // would destroy that record's evidence and leave the trail in the wrong place.
  // The link must be Cloudinary's own, or a reworded one could hide the sharing.
  let canonical: string | null;
  try {
    canonical = await canonicalUrl(env, publicId);
  } catch {
    console.error('cloudinary_lookup_failed', requestId, field);
    return errResp(502, 'file_host_failed');
  }
  if (canonical !== null) {
    if (canonical !== url) return errResp(409, 'unsupported_file');
    if (
      REMOVABLE_FIELDS.some((f) => f !== field && text(f) === url) ||
      (await isUsedElsewhere(env, accessToken, url, requestId))
    ) {
      return errResp(409, 'shared_file');
    }
  }

  // An unfinished removal keeps its first reason and admin.
  const callerName =
    (caller as { fields?: FsFields }).fields?.displayName?.stringValue ?? '';
  const trail: FsFields = existing ?? {
    state: str('pending'),
    reason: str(reason),
    removedByUid: str(callerUid),
    removedByName: str(callerName),
  };
  const removedAt = {
    fieldPath: `removedFiles.${field}.removedAt`,
    setToServerValue: 'REQUEST_TIME',
  };

  if (!existing) {
    const recorded = await commit(env, accessToken, [
      {
        update: { name: docName, fields: { removedFiles: map({ [field]: map(trail) }) } },
        updateMask: { fieldPaths: [`removedFiles.${field}`] },
        updateTransforms: [removedAt],
        currentDocument: { updateTime: doc.updateTime },
      },
    ]);
    if (!recorded.ok) {
      const body = await recorded.text();
      return /FAILED_PRECONDITION|ABORTED/.test(body)
        ? errResp(409, 'changed')
        : errResp(500, 'server_error');
    }
  }

  const destroyed = await destroyImage(env, publicId).catch(() => false);
  if (!destroyed) {
    console.error('cloudinary_destroy_failed', requestId, field);
    return errResp(502, 'file_host_failed');
  }

  const status = str(text('status'));
  const cleared = await commit(env, accessToken, [
    {
      update: {
        name: docName,
        fields: { [field]: str(''), removedFiles: map({ [field]: map({ state: str('removed') }) }) },
      },
      updateMask: { fieldPaths: [field, `removedFiles.${field}.state`] },
      updateTransforms: [removedAt],
      currentDocument: { exists: true },
    },
    {
      // Fixed id: overlapping retries write one entry, not two.
      update: {
        name: `${docName}/history/fileRemoved-${field}`,
        fields: {
          event: str('fileRemoved'),
          actorUid: trail.removedByUid,
          from: status,
          to: status,
          note: trail.reason,
          field: str(field),
        },
      },
      updateTransforms: [{ fieldPath: 'at', setToServerValue: 'REQUEST_TIME' }],
    },
  ]);
  if (!cleared.ok) {
    console.error('clear_link_failed', requestId, field);
    return errResp(500, 'server_error');
  }
  return json(200, { ok: true });
}
