# Circle request notifications

Supabase Realtime refreshes Circle request status and unread counts while the
app is active. Firebase Cloud Messaging delivers system notifications when the
app is in the background or closed.

## Android app configuration

The Firebase Android app must use package `com.dimi.dimi_app`. Its client
configuration is `android/app/google-services.json`; the Google Services Gradle
plugin is applied when that file exists. DIMI registers the Firebase
Installation ID (FID) against the signed-in Supabase user and unregisters it
before sign-out.

## Supabase push delivery setup

The Android JSON file is client configuration and does not contain a private
server credential. In Firebase Project Settings → Service Accounts, create or
select a service account with Firebase Cloud Messaging send permission. Store
its JSON only as a Supabase secret; do not commit it.

After authenticating the Supabase CLI and applying local migrations, set secrets
and deploy the function:

```sh
supabase db push --remote miukfilerxujorkyceed
supabase secrets set CIRCLE_WEBHOOK_SECRET="<random-long-secret>" FIREBASE_SERVICE_ACCOUNT_JSON="<service-account-json>"
supabase functions deploy circle-push-notification --project-ref miukfilerxujorkyceed
```

In Supabase Database Webhooks, create an `INSERT` webhook for
`public.circle_notifications` targeting:

```text
https://miukfilerxujorkyceed.supabase.co/functions/v1/circle-push-notification
```

Add the request header `x-circle-webhook-secret` with the same value as
`CIRCLE_WEBHOOK_SECRET`. The database inserts a notification in the transaction
that sends, accepts, or declines a Circle request; the webhook delivers the
push after the transaction commits. Realtime remains the active-app sync path.
