# App Store listing

What goes into App Store Connect for Complice (iOS). The header (`store/frames/header.html`, 5244x2950), screenshots and the preview come from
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
| Terms of Use (linked from the app) | https://github.com/tchardonnens/complice/blob/main/TERMS.md |
| Marketing URL | https://github.com/tchardonnens/complice |
| Copyright | 2026 Thomas Chardonnens |
| Content rights | Uses third-party content: GIFs and stickers from GIPHY, through its API |

## Version page

**Promotional text (170)**

> Just the two of you. Play Mood keeps everything until you both say stop, and with no signal, messages go phone to phone by Bluetooth. Encrypted end to end.

**Description**

> Complice is a messaging app for exactly two people: you and your partner.
>
> JUST THE TWO OF YOU
> No contacts, no groups, no feed. Pair your phones once with a code and Complice is your shared space.
>
> PLAY MOOD
> Normally, messages vanish 30 seconds after they've been seen and photos can be opened once. Invite your partner to Play Mood: once you both agree, nothing vanishes until one of you ends it. Photos can be viewed again, and the newest one fills the background of your conversation. End it, and its messages and opened photos vanish.
>
> NO SIGNAL? STILL TALKING
> On a plane, in the metro, at a festival: when there's no internet, Complice finds your partner's phone nearby and sends your messages straight to it over Bluetooth or Wi-Fi, still encrypted end to end. Messages written offline wait on your phone and leave by themselves as soon as a way opens.
>
> VIEW-ONCE PHOTOS
> Send a photo that disappears once it's opened, or ask your partner for one with a single tap. Photos stay blank in screenshots and screen recordings.
>
> MESSAGES THAT DON'T LINGER
> Chat, react, reply, send stickers and GIFs. Messages vanish 30 seconds after they've been seen.
>
> SHARE HOW YOU FEEL
> Pick a mood and add a note. It shows up in the app and in your partner's Home Screen and Lock Screen widgets.
>
> PRIVATE BY DESIGN
> Everything is encrypted end to end with the Signal Protocol, including its post-quantum protection. Our server only relays data it can't read. No email, no phone number, no ads, no tracking. Compare safety numbers to check that it's really them.
>
> Complice is open source: github.com/tchardonnens/complice

**Keywords (100)**

> couple,partner,boyfriend,girlfriend,love,private,encrypted,messenger,offline,bluetooth,mood,photos

**Screenshots (6.9")**, in this order. The first three show in search results.

1. Just the two of you
2. Make it last, together (Play Mood)
3. No signal? Still talking (Bluetooth)
4. Feel close all day (mood on the Lock Screen widget; `store/frames/mood-lockscreen.html`)
5. Gone once seen (view-once photos)
6. Even we can't read it (relay diagram and safety numbers; `store/frames/relay.html`)

**What's New**: the newest entry of `Shared/Changelog.swift`.

## Age rating

Complice is for people **13 and older** (TERMS.md). Answer Apple's questionnaire (updated 2025–2026) like this:

| Question | Answer | Why |
| --- | --- | --- |
| In-App Controls › Parental Controls | No | |
| In-App Controls › Age Assurance | **Yes** | `AgeCheck.swift` uses the Declared Age Range API where the law asks |
| Capabilities › Unrestricted Web Access | No | Links open in Safari, outside the app |
| Capabilities › User-Generated Content | No | Apple means content broadly distributed to many users; Complice's only go to one partner |
| Capabilities › Messaging and Chat | **Yes** | |
| Capabilities › Social Media | No | No feed, no discovery, nothing reaches more than one person |
| Capabilities › Advertising | No | |
| Mature themes, violence, sexual content, profanity, horror, medical, alcohol/tobacco/drugs, gambling, contests, loot boxes | **None** | GIPHY results are capped at PG-13 by the server (`server/src/media.rs`) |

The questionnaire alone gives 4+. Under **Age Rating › Override**, choose **13+**, so the store, Screen Time and the age laws see the same minimum age as the terms.

## Legal

| Field | Value |
| --- | --- |
| License Agreement | Apple's standard EULA. TERMS.md adds to it and is linked from the app. |
| EU Digital Services Act trader status | **Not a trader** (a free app, no business). Change it to trader, which publishes an address, phone and email, if Complice ever earns money. |
| In the app | Settings › About: Privacy Policy, Terms of Use, Help & Support, Report a Problem, Licenses. Setup says "you confirm you're 13 or older". |

## App Privacy

Tracking: **No**. Data collected, each **linked to the user**, used for **App Functionality** only:

| Data type | Why |
| --- | --- |
| Contact Info › Name | The display name each partner picks, which the server stores. |
| Identifiers › User ID | Each phone's public key, which identifies it to the server. |

Not collected: messages, photos, moods, reactions and shared locations are end-to-end encrypted, and the server can't read
them, which Apple does not count as collection. GIF searches pass through the server to GIPHY and are not kept.

## Export compliance

The app uses non-exempt encryption (Signal protocol), and the French declaration is filed with ANSSI. Apple is still
reviewing the documentation in App Store Connect, so there is no key value yet, and an upload that sets
`ITSAppUsesNonExemptEncryption` to true without one is refused.

Until then the iPhone app leaves the key out, and App Store Connect asks about encryption for each build. Answer
truthfully: yes, it uses non-exempt encryption, and attach the approved documentation. Never set the key to false.

Once Apple approves, add both keys to both apps in `project.yml`: `ITSAppUsesNonExemptEncryption: true` and
`ITSEncryptionExportComplianceCode` with the key value.

## App Review

Sign-in required: **No** (there is no account). The notes below give the reviewer a partner.
`tools/demo-partner.sh` must be running against the production server for the whole review.

> Complice is a private messenger for two people, so it needs a partner. We run a demo partner, "Alex", for you:
>
> 1. Open Complice, tap Continue, and enter any name.
> 2. Choose "I Have a Code" and enter: REVIEW_CODE
> 3. Alex joins your chat within seconds and greets you. Alex answers every message, opens the photos you send, and sends a photo when you tap ＋ › Ask for a Photo.
>
> Play Mood: tap ∞ at the top right and invite Alex. Alex joins within seconds; nothing vanishes until you end it.
>
> If you reinstall the app, join again with the same code: your new install replaces the old one. If you keep the same name after a reinstall, send Alex a message first.
>
> Deleting data and blocking: Settings › Leave Couple deletes this phone's data from our server and blocks the partner, who can't reach this phone again without a new invite. Abuse can be reported from Settings › About › Report a Problem. Complice has no public content, feed or discovery: only two people who exchanged a code can talk.
>
> Age: Complice is for people 13 and older. Where iOS says age assurance applies, the app asks for the age range with the Declared Age Range API and stays closed to anyone under 13.
>
> Encryption: messages use the Signal Protocol (libsignal). Notifications are optional. Bluetooth and local network are used only to send messages to the partner's phone nearby when there is no internet; trying it needs two iPhones near each other with no internet.
>
> Location: only when you share it, from ＋ › Location. The background location mode is for Share Live Location, which keeps sending your position to your partner (end-to-end encrypted) for the 1 to 12 hours you choose, or until you tap Stop Sharing; iOS shows the location indicator meanwhile.
