# Enabling Gmail import (personal use)

**Read Gmail for transactions** (More → Settings → Email import) finds bank
alert emails in your Gmail and puts them in the same review queue as SMS
import. It uses the Google Cloud project and Android OAuth client you already
set up for Drive backup (`docs/GOOGLE_DRIVE_SETUP.md`): do that first, then
the three steps below. Nothing is published or reviewed by Google.

## 1. Switch on the Gmail API

Google Cloud Console → the project that holds the app's Android OAuth client →
**APIs & Services → Library** → search **Gmail API** → **Enable**.

Without it, the import says *"The Gmail API is not switched on for this app's
Google Cloud project."*

## 2. Add the read-only Gmail scope

**APIs & Services → OAuth consent screen** (in newer consoles: **Google Auth
Platform → Data access**) → **Add or remove scopes** → tick
`https://www.googleapis.com/auth/gmail.readonly` → **Update** → **Save**.

That is the only Gmail permission the app asks for. It can read mail; it
cannot send, delete, label or change anything.

## 3. Keep the app in Testing, with yourself as a test user

**OAuth consent screen → Audience** (or **Test users**): the publishing status
stays **Testing**, and the Gmail address you will read from is listed as a
test user. It already is if you added it for Drive.

## Using it

1. More → Settings → **Read Gmail for transactions**. Google asks which
   account to use and shows **"Google hasn't verified this app"** — that is
   expected for a personal app with a Gmail permission: tap **Continue**, then
   allow read access.
2. More → **Import from Gmail** scans alert emails since your last review
   (at most 30 days back), exactly like Import from SMS: nothing is saved until
   you tick and import.

### Things to know

- **Weekly re-approval.** While the app is in Testing, Google ends the grant
  after about 7 days. The next import then says Gmail refused access; tap
  **Connect Gmail** and allow it again. (Moving the consent screen to *In
  production* without verification avoids this, at the cost of the warning
  screen staying; it is limited to 100 users.)
- **SMS and email together.** A payment imported from one is not offered
  again by the other: an alert is hidden when a transaction imported from the
  other source has the same amount, direction and account within a day. A
  payment still waiting in both queues shows only in the SMS one: the Gmail
  queue leaves out an email when the phone has an SMS for the same payment
  (one SMS hides one email, so two real same-amount payments both show). A
  bank's alert and the merchant's receipt for the same purchase (both by
  email) are folded into one row.
- **What is read.** Only mail matching a transaction-alert search
  (debited / credited / spent / txn / A/c / card ending / UPI, excluding the
  Promotions and Social tabs), at most 300 messages per scan. Only the part of
  each email that reads as a transaction is parsed; footers are skipped.
- **Disconnecting.** Import from Gmail → ⋮ → **Disconnect Gmail** gives the
  access back to Google. Already-imported transactions stay.
- **Formats.** Emails are read by the same parser as SMS alerts. If a bank's
  email is not picked up, its wording differs from the SMS templates the
  parser knows — a sample (with account numbers masked) is enough to add it.
