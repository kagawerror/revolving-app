# rev_app — Modules and What They Do

**Revolving Fund** is a Flutter app for running company petty-cash (revolving) funds.
A fund **incharge** hands out cash and records each spend with a photo and a signature.
An **approver** reviews the spend after the cash has gone out. The incharge then groups
released spends into a **replenishment** report that refills the fund. **Admins** set up
companies, funds and users.

Backend: Firebase Auth + Firestore (free Spark tier, no Cloud Functions). Photos go to
Cloudinary. Push notifications go through OneSignal and a Cloudflare Worker relay.

Each feature lives in `lib/features/<name>/` and has three layers:
`domain/` (models and rules, plain Dart), `data/` (Firestore code) and
`presentation/` (screens and Riverpod providers).

---

## At a glance

| # | Module | What it does | Who uses it |
|---|--------|--------------|-------------|
| 1 | `auth` | Login, first-time admin setup, forced password change | Everyone |
| 2 | `admin_users` | Create and edit users, assign funds to incharges, reset passwords | Admin |
| 3 | `companies` | Companies, funds, fund balance adjustments | Admin, CEO |
| 4 | `requests` | Spending requests: create, release cash, sign, review, reject, aging | Incharge, Approvers |
| 5 | `replenishment` | Bundle released requests into a refill report; full and partial liquidation | Incharge |
| 6 | `fund_audit` | Cash count (Proof of Cash) with OCR and a PDF export | Incharge |
| 7 | `dashboard` | Fund totals, use of budget, activity history | Admin, CEO, Approvers |
| 8 | `reports` | Released and replenishment reports by period; PDF, Excel and CSV export | Approvers, Admin |
| 9 | `notifications` | In-app alerts, alert bell, low-balance banner | Everyone |
| 10 | `messaging` | Push notifications (OneSignal + relay) | System |
| 11 | `sync` | Offline-first outbox: release cash without signal, sync later | Incharge |
| 12 | `config` | Cloudinary (photo storage) settings | Admin |
| 13 | `profile` | User's own profile screen | Everyone |
| 14 | `update` | In-app update check and APK install | Everyone |
| 15 | `welcome` | Welcome screen shown on every app launch | Everyone |

---

## 1. Auth — `lib/features/auth`

Handles signing in and getting the first admin in place.

- **Login** (`/login`): email and password through Firebase Auth.
- **Bootstrap** (`/setup`): creates the first admin when the system is empty.
- **Forced password change** (`/change-password`): new users must set their own password
  on first login.
- **`AppUser` and `UserRole`**: roles are `admin`, `ceo`, `manager`, `superior`,
  `incharge` and `employee`. The role decides the home screen and what Firestore allows:
  - `canApprove`: superior, manager, ceo
  - `canManageFund`: incharge
  - `isAdmin`: admin

## 2. Admin Users — `lib/features/admin_users`

User management for admins (`/admin/users`).

- Create and edit users and set their role and company.
- **Assign funds to an incharge.** An incharge only sees funds assigned to them, and you
  confirm each assignment before it saves.
- **Password reset**: sends a Firebase reset email to the user.

## 3. Companies and Funds — `lib/features/companies`

Sets up companies and their funds. Supports more than one company (multi-tenant).

- **Companies**: add and edit. Admins can switch which company they are working in
  (company context bar).
- **Funds** (`/admin/create-fund`): name, budget, low-balance threshold and available
  balance. All money is stored as whole centavos.
- **Fund adjustment** (`/approvals/adjust-fund`): an admin or CEO adds cash to or deducts
  cash from a fund's available balance. The original budget does not change. The
  adjustment is added to the **Total budget** shown on the dashboard, and the screen
  shows the effect on the balance before you confirm.

## 4. Requests — `lib/features/requests`

The core module: each record is one cash spend from a fund.

**Lifecycle (release first):** the incharge releases cash first and an approver reviews it
afterwards.

```
created ──► released ──► acknowledged ──► replenished
   │           │   └──► disputed (cash returned to the fund; closed)
   │           └──► conflict ──► released / rejected
   └──► rejected
```

| Status | Meaning |
|--------|---------|
| `created` | Recorded, cash not yet handed out |
| `released` | Cash handed out; the fund balance has been deducted |
| `acknowledged` | Approver confirmed the spend |
| `disputed` | Approver challenged the spend; the unreplenished amount went back to the fund and the request is closed |
| `conflict` | An offline release would overdraw the fund; the incharge must fix it |
| `rejected` | Cancelled before release (no deduction) |
| `replenished` | Included in an approved replenishment |

Features:
- **Create request** (`/incharge/create`): amount, purpose and a proof photo.
- **Release flow**: checks the fund balance, captures the recipient's signature and
  deducts the balance inside a Firestore transaction. Each release adds an entry to the
  request's `history`.
- **Reject before release**: the incharge cancels a `created` request and no money moves.
- **Dispute**: one transaction marks the request `disputed`, credits its unreplenished
  amount to the fund, and records it as `returnedCentavos`. The request can no longer be
  replenished; a valid spend goes in as a new request. A release that has not synced yet
  cannot be acknowledged, disputed or replenished. Requests disputed before this existed have no `returnedCentavos`
  and stay replenishable.
- **Approver inbox** (`/approvals`, `/approvals/review`): acknowledge or dispute released
  spends.
- **Acknowledged worklist** (`/incharge/acknowledged`): reviewed spends ready to be
  replenished.
- **Conflict worklist** (`/incharge/conflicts`): spends that hit an overdraft when they
  synced.
- **Aging**: how long a spend has been waiting to be replenished. 0–30 days is green,
  31–60 amber, 61 and over red.
- **Remove a file** (admin only, any status): permanently deletes the request photo,
  release proof photo or signature, with a required reason. The admin relay checks the
  role, records the trail in the request's `removedFiles`, deletes the file from
  Cloudinary, then clears the link and adds a `fileRemoved` history entry. Everyone who can
  open the request sees who removed it, when and why. No replacement can be uploaded, and
  an unfinished removal can be retried. Hidden until `ADMIN_RELAY_URL` is set.
- **Request detail**: full breakdown, including each liquidation as its own row.

## 5. Replenishment — `lib/features/replenishment`

Refills the fund by settling released spends.

- The incharge picks released requests and submits a replenishment report.
- **Auto-approve**: submitting the report credits the fund straight away; no approver
  step is needed. The older `submitted → approved/rejected` path is kept for reports that
  were already in progress.
- **Liquidation**: a request can be liquidated in full or in part. Remarks are recorded
  for both, and the liquidation history keeps each entry.
- Report lifecycle: `draft → approved` (or `rejected` when a draft is discarded).

## 6. Fund Audit — `lib/features/fund_audit`

A physical cash count (Proof of Cash) for one fund (`/incharge/audit`).

- Enter the count for each banknote and coin, or **scan a count sheet with OCR**
  (Google ML Kit).
- Compares counted cash with the expected balance and records the variance. A positive
  variance means cash is short; a negative one means there is extra cash.
- Gives a verdict and lets you export a **PDF**.
- Audits can't be edited or deleted once saved; Firestore rules enforce this. Each count
  is a new record.

## 7. Dashboard — `lib/features/dashboard`

A summary of all funds in a company.

- Total budget (budget plus adjustments), cash disbursed, available balance and the share
  of the budget used.
- **Activity history**: filter by month and year; loads more pages after 50 entries.

## 8. Reports — `lib/features/reports` (`/reports`)

Reports for a chosen period (daily, monthly, and so on).

- **Released report**: every request released in the period.
- **Replenishment report**: replenishments in the period.
- Export as **PDF, Excel (XLSX) or CSV**, then share the file.

## 9. Notifications — `lib/features/notifications`

- In-app alert list and an **alert bell** that shows the number of unread alerts.
- **Low-balance banner**: shown when a fund drops below its threshold.

## 10. Messaging (Push) — `lib/features/messaging`

- Registers the device with OneSignal when the app starts.
- Sends push notifications through the Cloudflare Worker relay (`relay/`).
- Pushes are sent only **after** the Firestore write succeeds and never block it.
- Push is off if the app was built without relay settings (`AppSecrets.hasPushRelay`).

## 11. Sync (Offline-first) — `lib/features/sync`

Lets the incharge release cash with no internet connection.

- Releases are queued in a local **outbox** and proof images are saved on the device.
- The **sync engine** sends queued entries in order when the device is back online.
  Failed entries are retried up to a limit and then marked as failed.
- **Optimistic balance**: the balance on screen already reflects queued releases.
- **Conflict detection**: if a queued release would overdraw the fund on the server, the
  request moves to `conflict`.
- The money itself is only deducted once, on the server.
- A pending-sync indicator shows how many releases are still queued.

## 12. Config — `lib/features/config` (`/admin/cloudinary`)

- An admin sets the Cloudinary account used for photo uploads, stored in Firestore.
- Falls back to the values built into the app (`.env`).

## 13. Profile — `lib/features/profile` (`/profile`)

- Shows the signed-in user's details and lets them edit their own profile.

## 14. Update — `lib/features/update`

Updates for the self-hosted Android app (not published on the Play Store).

- Compares the installed version with a version file on the update server.
- Prompts the user to update, then downloads and installs the APK.
- Remembers skipped or failed versions so the same update doesn't prompt again on every
  launch.

## 15. Welcome — `lib/features/welcome`

- A greeting screen on every cold start. It stays until the user taps **"Let's Go"**.
- The app loads in the background behind it.

---

## Shared code

### `lib/core/`
| Folder | Purpose |
|--------|---------|
| `money/` | `Money` type that stores whole centavos (never `double`) |
| `error/` | `Result<T>` (Ok/Err) and `Failure` types, and how errors are shown in the UI |
| `theme/` | App theme (Material 3) |
| `config/` | `AppSecrets`: build settings read from `--dart-define-from-file=.env` |
| `validation/` | Shared form checks |
| `widgets/` | Shared UI parts: balance hero card, stat card, status pill, empty state, skeleton loader, success overlay, and others |

### `lib/services/`
| Service | Purpose |
|---------|---------|
| `firebase/` | `firebaseAuthProvider` and `firestoreProvider`, the only place Firebase is set up |
| `cloudinary/` | Uploads proof photos |
| `image/` | Picks and compresses images |
| `messaging/` | Wraps the OneSignal SDK |
| `share/` | Shares files (exported reports and PDFs) |

### `lib/routing/app_router.dart`
GoRouter sends each user to a home screen based on their role:
- Admin → `/admin`
- Incharge → `/incharge`
- Approvers (superior, manager, ceo) → `/approvals`

---

## How it all connects (typical flow)

1. **Admin** creates a company, a fund and users, then assigns the fund to an incharge.
2. **Incharge** creates a request, **releases** the cash (photo and signature) and the fund
   balance goes down. This works offline through `sync`.
3. **Approver** gets a push notification, then **acknowledges** or **disputes** the spend.
   A dispute returns the cash to the fund and closes the request.
4. **Incharge** liquidates the spends and submits a **replenishment**. The fund is
   credited back.
5. **Incharge** runs a regular **fund audit** (cash count) to check the cash on hand.
6. **Management** uses the **dashboard** and **reports** to monitor the funds and export
   records.
