# DIMI Circle two-account test checklist

Use two real DIMI Google accounts on separate app installs or isolated app data.
Do not use production users for destructive tests. Capture the app version,
device, OS, test account labels (not email addresses), and result for each item.

## Setup

- [ ] Sign in as Account A and Account B on separate devices or isolated installs.
- [ ] Give each account a unique Circle username and display name.
- [ ] Keep Planner, To-Dos, Reminders, Finance, and private notes populated with
  recognizable test-only data so the network payload can be checked for leaks.
- [ ] Confirm both accounts start with no friendship and no pending request.

## Discovery and requests

- [ ] From A, search for B by exact username and a username prefix.
- [ ] Confirm results show only fields allowed by B's profile visibility.
- [ ] From A, send B a request; confirm A sees it under Sent and B sees it under
  Received, with a request notification for B.
- [ ] Tap Add repeatedly on A before sync finishes; confirm only one pending
  request and one notification are created.
- [ ] Cancel from A; confirm it disappears from both request lists and cannot be
  accepted from B's stale request view.
- [ ] Repeat the request. Reject it from B; confirm no friendship is created.
- [ ] Send again and accept from B; confirm both accounts see a mutual friend,
  no follower/following state, and an acceptance notification for A.

## Feed, profile, and privacy

- [ ] Enable progress, streak, and heatmap sharing on B; publish a test daily
  aggregate; confirm A sees completed/total, streak, heatmap, and activity time.
- [ ] Confirm heatmap values cover the expected year and do not include task,
  event, reminder, finance, or note descriptions.
- [ ] Disable progress sharing on B; refresh A's feed and profile. Progress
  values must disappear, including after navigating away and back.
- [ ] Disable streak sharing; confirm streak values disappear.
- [ ] Disable heatmap sharing; confirm heatmap values disappear.
- [ ] Make B private and remove the friendship; confirm A cannot open B's
  profile or summaries. Restore friendship and verify access follows B's sharing
  controls.
- [ ] Block A from B; confirm friend access and pending requests are revoked in
  both directions. Confirm A cannot rediscover B or retrieve B's profile/feed.
- [ ] Remove the block and verify no friendship is silently restored.
- [ ] Set and clear optional bio, WhatsApp, and Instagram values; verify privacy
  rules and link validation.

## Offline queue and recovery

- [ ] On A, go offline, send a request to B, fully close DIMI, and reopen it.
  Confirm the request remains pending in the UI and the local queue survives.
- [ ] Restore connectivity and wait for automatic sync; confirm the request
  appears once on B and the queue item is removed from A.
- [ ] Repeat with an offline profile/privacy update and a daily summary; verify
  only the latest intended aggregate is published and never any source records.
- [ ] Force a transient failure (for example, disable connectivity during an
  RPC); verify retry eventually succeeds without duplicate requests or notices.
- [ ] Remove or block a friend while online; verify feed/profile cache is
  cleared after the server response and access stays revoked after app restart.

## Account isolation and existing DIMI data

- [ ] Sign out of A and sign in as B on the same install. Verify A's Circle
  profile, requests, friends, feed, notifications, and queued operations are not
  shown or uploaded as B.
- [ ] Switch back to A and verify A's own cached Circle data returns only under
  A's account context.
- [ ] Inspect Supabase requests/payloads and confirm no Planner event rows,
  task descriptions, reminders, finance records, or private notes are sent.
- [ ] Verify Planner, To-Dos, Reminders/notifications, Finance, and normal
  Google sign-in still work for both accounts.

Record every result as Pass, Fail, or Blocked. For failures, include steps,
expected/actual behavior, timestamp, and sanitized logs. Never include access
tokens, passwords, or private user content in the report.
