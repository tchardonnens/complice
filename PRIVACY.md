# Complice privacy policy

Last updated: 18 December 2026

Complice is a messaging app for two people. It is built so that nobody but the two of you can read what you share, including the people who run Complice.

## What we can't see

Your messages, moods, photos, stickers, reactions, link previews and the locations you share are encrypted on your phone with the Signal Protocol before they leave it. Only your partner's devices hold the keys to decrypt them. The Complice server stores and relays only this encrypted data.

## What the server keeps

To deliver messages, the server keeps:

- the name you chose in the app and the public keys of your devices (never the private keys, which stay on your phone);
- your device's push notification token, so it can tell your phone that something arrived (notifications never contain what was sent);
- encrypted messages until your partner's phone has received them, and encrypted photos until they are opened (or until Play Mood ends);
- who sent something to whom, and when, as long as the item above is kept;
- whether Play Mood is on, and requests to save a photo.

There is no email address, phone number, password or contact list. There are no ads, analytics or tracking.

## Other services

- **Cloudflare** sits in front of the server and handles the connection, so it sees your IP address.
- **Apple** delivers push notifications.
- **GIPHY**: when you search for a GIF or sticker, the server sends your search words to GIPHY and fetches the results for you. GIPHY never sees your phone.
- **Apple Maps** draws the maps in the app and finds the places nearby or that you search for, when you share a location. Your phone asks Apple for these directly; the Complice server isn't involved.
- **Location**: Complice uses your location only when you share it, and while a live location you started is running (iOS shows the location indicator meanwhile). It goes to your partner end to end encrypted, and to no one else.
- **Link previews** are made on the sender's phone, which loads the linked page. Your partner's phone never contacts the site.

## Deleting your data

In the app, open **Settings › Leave Couple**. Your phone forgets its keys and your conversation, and the server deletes everything it keeps about your phone: name, keys, push token and waiting messages. Once both of you have left, the server deletes the couple and its photos.

Messages and opened photos also disappear from both phones 30 seconds after they have been seen, unless Play Mood is on.

## Children

Complice is not meant for children under 13.

## Changes and contact

Any change to this policy will appear on this page. For questions, open an issue at https://github.com/tchardonnens/complice/issues.
