# Disputing a release returns the money to the fund

**Date:** 2026-12-23
**Status:** Approved and implemented
**Size:** Small change (moves money, so fully tested)

## Why

Approvers dispute a release when they find a wrong attachment. Today that only
flags the request: the cash stays deducted until the incharge replenishes it.
The dispute should reverse the release and return the amount to the revolving fund.

## Decided with the user

- Disputing returns the money immediately. The incharge does not confirm it.
- The disputed request is then closed for good. A valid spend goes in as a new
  request with the correct attachment, and is released again.
- The return happens as part of the dispute itself (approach 1 below).
- Existing disputes stay as they are and remain replenishable.
- An offline release cannot be disputed until it has synced.
- The released report keeps the original release, marked "Disputed – returned".
- The dispute screen states the exact amount going back to the fund.

## Approaches

1. **Return the money inside the dispute (chosen).** One transaction, so status
   and balance cannot disagree. Old and new disputes share a status and are told
   apart by the recorded returned amount.
2. **Separate "Returned" status.** More explicit, but adds a status to every
   list, report and rule for two things that always happen together.
3. **Automatic replenishment (ruled out).** Replenishment reports would list
   disputed spends as valid ones.

## Design

**Request.** New integer field `returnedCentavos`, default 0. Above 0 means
"disputed and returned". `remaining` becomes amount − replenished − returned, so
a returned request has nothing outstanding.

**Dispute transaction.** Re-read the request and fund, then check that the
transition is legal and the release is not `localPending`. In one commit:
- request: `disputed`, the existing dispute fields, and
  `returnedCentavos = amount − replenished`
- fund: available balance + that amount, with low/active status recalculated;
  `replenishing` is kept. Budget and adjustments do not change.
- history: the dispute event, including the returned amount
- notification: the existing incharge alert, saying the amount was returned to
  the fund. The reason stays out of it.

The amount calculation is a pure, separately tested function.

**No double credit.** Starting, submitting and approving a replenishment all
count `returnedCentavos`. If a request is disputed while it sits in an unfinished
report, submitting that report fails with a clear message.

**Fund audit.** Returned requests no longer count as outstanding cash. If the
beneficiary still holds the cash, the audit shows a shortage, as intended.

**Screens and reports**
- Dispute sheet: "₱X will be returned to the fund. This request will be closed."
- Returned requests show "Disputed – returned" and leave the replenish, aging
  and active fund lists. They stay in the Disputed list and request detail.
- Released report (screen, PDF, CSV, Excel): the row is marked, and the original
  released total is unchanged.

**Firestore rules.** A dispute that returns money must record the correct amount,
must not be on a `localPending` release, and must raise the fund balance by the same
amount in the same commit. Returned requests cannot be replenished.

## Out of scope

- Undoing a dispute, or replacing an attachment on a released request
- Tracking whether the beneficiary has physically handed the cash back
- Returning money for existing disputes

## Rollout

Deploy the rules first, then release the app. (Changed during implementation: the
original order was app first.) An outdated incharge app ignores `returnedCentavos`
and would replenish a returned request, crediting the fund twice; only the rules
can stop it.

The rules still accept a dispute without a return, so outdated approver apps keep
working the old way: no money moves and the request stays replenishable. Once
everyone has updated, that branch can be removed.

## Testing

- Return of full and partly replenished amounts; fund status recalculation
- Blocked: disputing twice, or disputing an unsynced release
- Blocked: replenishing a returned request, including from an unfinished report
- Existing disputes can still be replenished
- Audit, lists, reports and dispute sheet wording
- The project has no automated rules tests, so check the rules in the Firestore
  emulator before deploying.
- Update `docs/MODULES.md` to describe the new behaviour.
