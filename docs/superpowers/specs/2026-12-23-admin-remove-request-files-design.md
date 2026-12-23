# Admin can permanently remove files from a request

**Date:** 2026-12-23
**Status:** Approved and implemented; not deployed
**Size:** Small change (irreversible and removes evidence, so fully tested)

## Why

Admins need to remove files attached to a request. Removal must be permanent,
restricted to admins, and leave a reason and a trail.

## Decided with the user

- Only the `admin` role can remove files, on a request in any status.
- A reason is required and a trail is kept.
- It is a hard delete: the file itself is destroyed, not just unlinked.
- Delete only. No replacement file can be uploaded.
- The server does everything (approach A below).

## Approaches

- **A. The relay does everything (chosen).** It checks the role, records the
  reason, deletes the file and clears the link. The file, link and trail stay in
  step, and no client can skip the reason. Needs the relay deployed.
- **B. App clears the link, relay deletes the file.** Less server code, but a lost
  connection can leave the file online with no link to it.
- **C. App only.** No server, but the old URL still opens the file, so it is not a
  hard delete.

## Design

**Files covered.** Each is removed separately, with its own reason:

| File | Request field |
|---|---|
| Request photo | `proofImageUrl` |
| Release proof photo | `releaseProofUrl` |
| Recipient signature | `releaseSignatureUrl` |

**Trail.** New map on the request, `removedFiles.<field>`, holding `state`
(`pending` or `removed`), `reason`, `removedByUid`, `removedByName`, `removedAt`.
Only the relay can write it. The final step also adds a `fileRemoved` entry to the
request's history. The map is the trusted record, because the current rules let any
signed-in user create a history entry. The deleted URL is not stored in either.

**Relay.** New route `POST /admin/remove-request-file`, body
`{requestId, field, reason}`. It reuses the token and role checks from
`/admin/set-password`. The relay takes the file URL from the request document, never
from the app. Steps:

1. Verify the ID token and that the caller's stored role is `admin`.
2. Validate: `field` is one of the three, and the trimmed reason is 5–500 characters.
3. Read the request. Refuse if there is no file, if the release is `localPending`,
   if `pendingImageRef` is set, or if the URL is not an image in our Cloudinary cloud.
   Also refuse if another request, fund audit or profile uses the same file, so a
   request pointed at someone else's file cannot be used to destroy it.
4. Record the trail as `pending`, on condition that the request has not changed.
5. Delete the file with Cloudinary's signed destroy call, with `invalidate` on.
   "Not found" counts as success, so a retry can finish.
6. In one commit: clear the link, set the trail to `removed`, add the history entry.

If step 5 or 6 fails, the link and the `pending` trail remain and the admin can
retry. A retry keeps the original reason and admin. Asking again after success
returns success and changes nothing.

Responses: 200 done, 400 bad input, 401 not signed in, 403 not admin, 404 no such
request or file, 409 not synced or changed meanwhile, 502 Cloudinary failed,
500 anything else. Secrets, tokens, URLs and reasons are never logged.

**Firestore rules**
- No client may create a request with `removedFiles`, or change it.
- No client may fill a file field listed in `removedFiles`. Without this, the
  existing offline image backfills would accept a new upload into the emptied field.
- The request update rule is already near Firestore's 1000-expression limit, so the
  new checks must be cheap and tested in the emulator against every existing action.

**App**
- A "Remove file" button beside each file, for admins only, on both the request
  detail screen and the detail sheet. Hidden if `ADMIN_RELAY_URL` is not set.
- A confirmation sheet: names the file, says it cannot be undone, requires a
  reason, and has a red "Delete permanently" button.
- In place of the file, everyone who can open the request sees "File removed by
  [name] · [date]" and the reason. A `pending` removal shows "Removal not finished",
  with a Retry button for admins.
- The removed image is cleared from the image cache on the admin's device.
- The two offline backfills skip a removed file and finish cleanly, so a queued
  upload does not retry forever.
- Needs internet. Removals are never queued offline.

**Unchanged.** Status, amount, fund balance, replenishment and reports. Actions that
do not need the missing file, such as acknowledge, dispute and replenish, still work.

## Limits

- Copies already downloaded, screenshotted, or cached on other devices cannot be
  recalled. Cloudinary's delivery network may take a short time to drop its copy.
- If backups are enabled in the Cloudinary account, a backup copy may survive.
  Check this setting before rollout.
- Older history entries may still contain the old URL. It stops working once the
  file is destroyed.

## Out of scope

- Replacing or restoring a file
- Fund audit photos and profile pictures
- Removing several files at once
- Notifying other users about a removal
- A separate screen listing all removals

## Rollout

1. The user sets the relay secrets directly in Cloudflare: `CLOUDINARY_CLOUD_NAME`,
   `CLOUDINARY_API_KEY`, `CLOUDINARY_API_SECRET`, plus the existing `FB_PROJECT_ID`,
   `FB_CLIENT_EMAIL` and `FB_PRIVATE_KEY`. The service account needs
   `roles/datastore.user`, which already allows these writes.
2. Deploy the relay.
3. Deploy the Firestore rules.
4. Set `ADMIN_RELAY_URL` in `.env` and publish the app. This also turns on the
   existing admin password reset, which is hidden for the same reason today.
5. Try it on a throwaway request: the old URL must stop opening.

## Testing

- Relay: every refusal above, a non-admin, the order of steps, a Cloudinary failure,
  retry after each failing step, and repeating a finished removal
- App: button visible only to admins, reason required, the removed and unfinished
  notes, error messages, and backfills skipping a removed file
- Rules in the emulator: clients cannot write `removedFiles` or refill a removed
  file, and all existing request actions still pass
- Update `docs/MODULES.md`, `docs/USER_GUIDE.md` and `relay/README.md`
