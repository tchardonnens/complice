# App Store listing

What goes into App Store Connect for Complice (iOS). Screenshots and the preview come from
`tools/store-shots.sh`, `tools/store-frames.sh` and `tools/store-preview.sh`.

## App Information

| Field | Value |
| --- | --- |
| Name | Complice |
| Subtitle (30) | Private chat for two |
| Primary category | Social Networking |
| Secondary category | Lifestyle |
| Privacy Policy URL | https://github.com/tchardonnens/complice/blob/main/PRIVACY.md |
| Support URL | https://github.com/tchardonnens/complice/blob/main/SUPPORT.md |
| Marketing URL | https://github.com/tchardonnens/complice |
| Copyright | 2026 Thomas Chardonnens |
| Content rights | Uses third-party content: GIFs and stickers from GIPHY, through its API |

## Version page

**Promotional text (170)**

> A private space for the two of you: messages, view-once photos and moods, encrypted end to end with the Signal Protocol.

**Description**

> Complice is a messaging app for exactly two people: you and your partner.
>
> JUST THE TWO OF YOU
> No contacts, no groups, no feed. Pair your phones once with a code and Complice is your shared space.
>
> MESSAGES THAT DON'T LINGER
> Chat, react, reply, send stickers and GIFs. Messages vanish 30 seconds after they've been seen.
>
> VIEW-ONCE PHOTOS
> Send a photo that disappears once it's opened, or ask your partner for one with a single tap.
>
> SHARE HOW YOU FEEL
> Pick a mood and add a note. It shows up in the app and on your partner's home screen widget.
>
> PLAY MOOD
> When you both agree, messages and photos stay until you end it.
>
> PRIVATE BY DESIGN
> Everything is encrypted end to end with the Signal Protocol, including its post-quantum protection. Our server only relays data it can't read. No email, no phone number, no ads, no tracking. Compare safety numbers to check that it's really them.
>
> WORKS WITHOUT INTERNET
> Nearby, Complice can send messages straight to your partner's phone over Bluetooth and Wi-Fi.
>
> Complice is open source: github.com/tchardonnens/complice

**Keywords (100)**

> couple,partner,boyfriend,girlfriend,love,private,encrypted,messenger,relationship,mood,widget,photos

**What's New**: the newest entry of `Shared/Changelog.swift`.

## Age rating

Answer the questionnaire with: messaging and chat between users: **Yes**; user-generated content: **Yes**
(private, between the two partners only); unrestricted web access: **No**; everything else (violence,
sexual content, profanity, gambling, alcohol, medical, contests, advertising): **No / None**.

## App Privacy

Tracking: **No**. Data collected, each **linked to the user**, used for **App Functionality** only:

| Data type | Why |
| --- | --- |
| Contact Info › Name | The display name each partner picks, which the server stores. |
| Identifiers › User ID | Each phone's public key, which identifies it to the server. |

Not collected: messages, photos, moods and reactions are end-to-end encrypted, and the server can't read
them, which Apple does not count as collection. GIF searches pass through the server to GIPHY and are not kept.

## Export compliance

`ITSAppUsesNonExemptEncryption` is true. The French declaration is filed with ANSSI; once App Store
Connect approves the documentation, add its key to both apps in `project.yml` as
`ITSEncryptionExportComplianceCode`.

## App Review

Sign-in required: **No** (there is no account). The notes below give the reviewer a partner.
`tools/demo-partner.sh` must be running against the production server for the whole review.

> Complice is a private messenger for two people, so it needs a partner. We run a demo partner, "Alex", for you:
>
> 1. Open Complice, tap Continue, and enter any name.
> 2. Choose "I Have a Code" and enter: REVIEW_CODE
> 3. Alex joins your chat within seconds and greets you. Alex answers every message, opens the photos you send, and sends a photo when you tap ＋ › Ask for a Photo.
>
> If you reinstall the app, join again with the same code: your new install replaces the old one. If you keep the same name after a reinstall, send Alex a message first.
>
> Deleting data: Settings › Leave Couple deletes this phone's data from our server.
>
> Encryption: messages use the Signal Protocol (libsignal). Notifications are optional. Bluetooth and local network are used only to send messages to the partner's phone nearby when there is no internet.
