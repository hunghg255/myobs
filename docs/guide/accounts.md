# Twitch, YouTube and chat

Sign in to Twitch and YouTube in **Settings → Accounts**. Then myobs can:

- put your stream key into a destination;
- set the Twitch title and category;
- show both chats in one panel and send to both.

<div class="screenshot">

![Settings, Accounts: Twitch and YouTube cards and the chat options](../images/accounts.png)

</div>

## Client ids

Each platform needs an app of your own. myobs ships no client id.

| Platform | Where | What to enter |
|---|---|---|
| Twitch | [dev.twitch.tv](https://dev.twitch.tv/console/apps), client type **Public** | Client ID |
| YouTube | Google Cloud, YouTube Data API v3, OAuth client type **Desktop app** | Client ID and client secret |

You can also set them in the environment:

| Variable | For |
|---|---|
| `MYOBS_TWITCH_CLIENT_ID` | Twitch |
| `MYOBS_YOUTUBE_CLIENT_ID` | YouTube |
| `MYOBS_YOUTUBE_CLIENT_SECRET` | YouTube |

A field in Settings wins over the environment. Google's desktop secret is
not confidential, so it may sit in the profile.

## Signing in

| Platform | How |
|---|---|
| Twitch | Device code. myobs shows a code and opens twitch.tv/activate. Accept there. |
| YouTube | PKCE. myobs opens Google's page. Google sends the browser back to a one-shot server on `127.0.0.1`. |

The tokens are saved in `accounts.json` beside the profile. On Linux and
macOS only you can read that file. An expired token is renewed on its own.

## Stream key, title and category

- **Use my stream key** puts the key into your first Twitch or YouTube
  destination. If there is none, myobs adds one.
- For Twitch, **Load** reads the title and category. **Save** writes them.
  The category is found by name.

## Chat

Open the **Chat** tab of the side panel.

<div class="screenshot">

![The chat tab: Twitch and YouTube states, the messages and the composer](../images/chat.png)

</div>

- **Connect chat** connects every chat that can start.
- The chat also connects when you go live, unless you turn that off.
- Twitch: the channel in Settings, or your own. Without signing in, the
  chat is read only.
- YouTube: myobs waits for a live broadcast, then reads its chat.
- A message you send goes to every connected chat that accepts it.
- Super Chats show their amount.
- Twitch emotes and YouTube's own emojis are drawn in the text. A picture
  not loaded yet shows its name.
- Badges come before the name. Signed in to Twitch, they are the
  channel's pictures. Otherwise each kind has a glyph:

| Glyph | Badge |
|---|---|
| red camera | broadcaster or channel owner |
| green sword | moderator |
| pink gem | VIP |
| violet star | subscriber |
| green star | YouTube member |
| check | verified or partner |

Pictures are PNG, fetched once and kept for the session (at most 512).
Animated emotes are shown still.

| Dot | Meaning |
|---|---|
| gray | off |
| yellow | connecting |
| green | connected |
| red | failed: sign in again |
