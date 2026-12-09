# Uploading to YouTube from Editroom

Editroom uploads using your own Google Cloud project, so you don't depend on anyone else's quota or keys. You only need to set it up once.

## 1. Create the project and turn on the API

1. Open the [Google Cloud console](https://console.cloud.google.com/) and create a project, for example "Editroom uploads".
2. Go to **APIs & Services › Library**, search for **YouTube Data API v3**, and click **Enable**.

## 2. Set up the consent screen

1. Go to **APIs & Services › OAuth consent screen** (shown as **Google Auth Platform** in newer consoles).
2. Choose **External** and fill in the app name and your email.
3. Add these scopes under **Data access**:
   - `https://www.googleapis.com/auth/youtube.upload`
   - `https://www.googleapis.com/auth/youtube.force-ssl` (needed for adding captions)
4. Under **Audience**, add the Google account that owns your channel as a test user.
5. **Recommended:** click **Publish app** so the app is "In production". While it's in *Testing*, Google ends every sign-in after 7 days and you'd have to sign in again each week. You don't need Google's verification just for yourself. When you sign in, Google warns that the app isn't verified; click **Advanced › Go to … (unsafe)** to continue.

## 3. Create the OAuth client

1. Go to **APIs & Services › Credentials › Create credentials › OAuth client ID**.
2. Choose application type **Desktop app**.
3. Copy the **Client ID** and **Client secret**.

## 4. Sign in from Editroom

1. Choose **File › Upload to YouTube…**.
2. Paste the client ID and secret, then click **Sign In with Google**.
3. Finish signing in in your browser, then come back to Editroom.

The secret and your sign-in are stored in your Mac's Keychain. Sign Out removes them and revokes the access.

## 5. Get public uploads (Google's audit)

YouTube keeps videos **private** when they're uploaded through the API from a project it hasn't audited, whatever visibility you choose. Until your project passes the audit, Editroom uploads the video and gives you a **Publish in YouTube Studio** link, so publishing takes one click.

To remove that step, apply for the audit with the [YouTube API Services audit and quota extension form](https://support.google.com/youtube/contact/yt_api_form). In the form, say that this is a private tool for uploading videos to your own channel, used by one person, and that the only API calls are `videos.insert`, `captions.insert` and `thumbnails.set`. The audit is free and can take a few weeks. Once it passes, Public uploads go straight to public.

## Quota

New projects get 10,000 quota units a day, and an upload uses a large share of them. That covers a handful of uploads a day, which is enough for one channel. If you run out, Editroom says so and you can try again the next day.
