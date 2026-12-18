DIMI 2.2.2 - More reliable notification actions

WHAT'S NEW
Fixed the Mark Done action on reminder notifications so it saves the change and opens the relevant part of DIMI. Notification actions now work more reliably when DIMI is opened from a notification, including after a snooze.

UPDATING DIMI
Install DIMI 2.2.2 from the website or open Settings > Check for Updates. Android will ask you to confirm installation.

Thanks for using DIMI!

---

DIMI 2.2.1 - Better video playback and sync recovery

WHAT'S NEW
YouTube playlists now support an embedded player with queue controls, more reliable watch progress, and an improved playlist import and search flow.

Circle pull-to-refresh retries pending cloud uploads before reloading shared activity. The sync queue recovers interrupted uploads and reports unresolved failures in Sync status. This release includes the Supabase trigger fix needed for Circle task updates.

Google sign-in, Firebase push notifications, and locally saved data are retained.

UPDATING DIMI
Open Settings > Check for Updates and install DIMI 2.2.1. Android will ask you to confirm installation. After updating, pull down on Circle to retry pending uploads; check Settings > Data & Sync > Sync status if an upload remains pending.

Thanks for using DIMI!

---

DIMI 2.2.0 - Shared progress, reliable sync, and a clearer Planner

WHAT'S NEW
This release brings together the Circle, Planner, sync, and update improvements made since DIMI 2.1.0.

Circle has separate Feed, Leaderboard, and Friends views. The feed shows friends' shared planner activity, puts recent activity first, and lets you expand longer task lists. Search can find Circle accounts and people in your feed. Friends are listed alphabetically, and opening a friend shows their profile, social links, and streak. Add and Remove actions now use clear green and red styling.

Circle activity includes a yearly Average Completion Rate (ACR) beside the activity heatmap. Planner ACR reflects the selected week or month by averaging completion rates across days with planned tasks. Progress sharing controls whether friends can see these statistics. Feed refresh is available on the Circle page.

Planner has Day, Week, and Month views. In Week view, selecting a date shows only that day's tasks, with statistics at the bottom. Month statistics appear above the calendar. The three statistics are Streak, Days Planned, and ACR. A day adds to a streak only when every planned task for that day is complete. Tasks can repeat on selected weekdays or calendar dates, and can be edited, moved, or deleted.

Sync fixes address task upload SQL typing and reminder version comparisons, so queued task and reminder changes can upload together and retry from Sync status. Circle refreshes shared activity as updates arrive and when connectivity returns. Existing Google sign-in and local-first data handling are retained.

Home keeps a compact update check beside the profile photo, with automatic checks refreshed hourly. Navigation supports swiping between pages, and push notifications use DIMI's status-bar icon.

UPDATING DIMI
Install this update from Settings > Check for Updates. If changes were waiting to upload, open Settings > Data & Sync > Sync status and tap Sync now after updating.

Thanks for using DIMI!

---

DIMI 2.1.5 - Easier update checks

WHAT'S NEW
The Home screen now keeps a compact update button beside your profile photo. It checks GitHub when opened and marks the button when an update is available. Automatic checks now refresh every hour instead of every twelve hours.

UPDATING DIMI
Open Settings > Check for Updates and install this release. Future updates can be checked from the Home screen at any time.

Thanks for using DIMI!

---

DIMI 2.1.4 - Reliable sync with existing reminders

WHAT'S NEW
Fixed a sync crash that occurred while comparing existing reminders with their Supabase versions. Tasks and reminders can now finish syncing together, including when a phone already has saved reminder rows.

UPDATING DIMI
Open Settings > Check for Updates and install the update. The app will retry queued changes during its next sync; you can also tap Sync now in Settings > Data & Sync > Sync status.

Thanks for using DIMI!

---

DIMI 2.1.3 - More reliable sync and Circle updates

WHAT'S NEW
Fixed a local SQL parameter typing error that could stop queued tasks from uploading. Sync now preserves retryable changes and lets you retry pending uploads from Settings > Data & Sync > Sync status.

Circle refreshes shared planner activity when a friend makes a change and when the connection returns. Google sign-in and the existing local-first flow are retained.

UPDATING DIMI
Open Settings > Check for Updates and install the update. After updating, open Sync status and tap Sync now once to retry changes that were waiting on the previous version.

Thanks for using DIMI!

---

DIMI 2.1.2 - Share progress and plan your routine

WHAT'S NEW
Circle now keeps friends' shared planner activity in sync as changes arrive, and lets you expand a feed card to see the rest of that day's tasks. Circle requests and feed states update more smoothly.

Planner tasks can now repeat by weekday or calendar date, with a chosen end point. Hold a task to edit it, set recurrence, move it, or delete it. Past days remain protected from new tasks.

Page tabs and navigation now respond to swipes with smoother transitions. Home also shows a download button when DIMI finds a newer version, using the existing in-app updater. Push notifications use DIMI's status-bar icon.

UPDATING DIMI
From DIMI 2.0.3, open Settings > Updates and tap Check Again to find this release. Download the APK in DIMI and confirm installation in Android. After updating, Home will show the download button when another release is available. Versions older than 2.0.1 need one manual installation before in-app downloads are available.

Thanks for using DIMI!

---

DIMI 2.0.2 - Find people in Circle by username

WHAT'S NEW
Edit your Circle username from your Circle Profile. Usernames are unique, lowercase, and 4 to 24 characters long. Search now matches usernames only and starts after you enter at least four characters. DIMI checks username availability before saving when online; changes remain local-first and sync when connectivity returns. The normal Profile page now keeps edits as drafts until you tap Save Changes, then saves them to the local database first and syncs them to Supabase when online.

UPDATE IN DIMI
From DIMI 2.0.1, open Settings > Updates, tap Check Again, then Download update. DIMI downloads the APK in the app, shows download progress, and opens Android's installation confirmation. Chrome and GitHub are not used for the download.

FIRST INSTALL OR OLDER VERSIONS
For a new installation, or an installed version older than 2.0.1, download DIMI.apk from this release page and install it once. Earlier versions do not include the in-app APK downloader. After installing 2.0.2, future releases can be downloaded in DIMI.

Thanks for using DIMI!

---
DIMI 2.0.1 — Smoother reminders and in-app updates

WHAT'S NEW
Planner events can now be added only for today or a future date. If a full-screen reminder ends without an action, DIMI snoozes it for five minutes and updates the linked Planner event. Tap the follow-up notification to open Planner at that event. Updates now download inside DIMI with visible progress; Android asks you to confirm installation. Circle, offline data, and Supabase sync remain available.

FIRST INSTALL
If your installed app is v2.0.0, install DIMI 2.0.1 once from the DIMI.apk release asset. Version 2.0.0 opens the download outside the app, so its updater cannot be changed remotely. Android may ask you to allow installation from the app you used to open the APK.

FUTURE UPDATES
After installing v2.0.1, open Settings > Updates in DIMI, tap Check for Updates, then Download update. DIMI downloads the APK in the app and shows progress. Android then displays its normal installation confirmation. The download does not open Chrome or GitHub.

Thanks for using DIMI!

---

# DIMI 2.0.0 — Circle and a better way to share your plan

Make progress together with Circle, plus a clearer way to share your plans.

• Find people by username, send or accept Circle requests, and see your friends' shared daily planner tasks, completion, streaks, and activity heatmaps.
• Choose what you share with Circle friends: your streak, activity heatmap, and planner events.
• Open Circle profiles to see their current streak and the social accounts they chose to share.
• Share a cleaner Planner image with your profile photo and name, the selected date, a completion summary, and easy-to-read event cards.
• Keep your personal details up to date with inline editing on the Profile page.
• Keep your day-to-day data available offline while DIMI syncs when you are back online.

Thanks for using DIMI!

---
What's new in DIMI 1.0.3

A smoother, more dependable day-to-day experience.

• The Home screen now shows a cloud animation while your dashboard syncs.
• Reminder sounds behave more consistently, including when your phone is face down.
• Reminder and planner alerts now show the correct follow-up after an action.
• Editing a completed planner event makes it active again.
• Finance pages stay in place when switching tabs.

Previous release: DIMI 1.0.2

• Improved the Home dashboard, planner, finance, reminders, and task screens.
• Made recent notes sync sooner across signed-in devices.
• Refined navigation and everyday interactions throughout the app.
