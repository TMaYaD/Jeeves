# Push a Capture into Jeeves from another Android app

Jeeves is a GTD inbox. This page is for a developer of an app that watches a
message source — email, WhatsApp, Slack, voicemail — and wants the items that
need attention to appear in the user's Jeeves Inbox, without Jeeves knowing
anything about the source.

## What it does

Any app on the phone can insert a Capture into the Jeeves Inbox in the
background. No screen opens, and Jeeves does not have to be running. The Capture
is on disk before your call returns.

- The same `id` from the same app makes **one** Capture, for ever. Sending it
  again changes nothing: the first send wins.
- The Capture syncs like any other, so it reaches the user's other devices.
- Jeeves shows your `link` on the Capture — in the Inbox, on the clarify screen
  and on the page of every Outcome the Capture is clarified into — beside the
  name **Android** gives your app. One tap opens the original in the app that
  owns it.
- Jeeves does not filter, review or group what you send. What to send is your
  app's decision, and so are your settings.

## What it does not do

- It does not read anything back out of Jeeves. There is no query.
- It does not update or delete a Capture.
- It does not ask the user to allow your app. Any app can already send to the
  Jeeves share target.

## Address

```
content://loonyb.in.jeeves.captures/inbox
```

The dev build uses `loonyb.in.jeeves.dev.captures`.

On Android 11 and later, your app has to declare that it talks to the provider,
or package visibility hides it:

```xml
<queries>
    <provider android:authorities="loonyb.in.jeeves.captures" />
</queries>
```

## Fields

Every value is a string. Lengths are counted in UTF-16 code units, which is
Kotlin's `String.length`, so an emoji counts as two. A value with an unpaired
surrogate is refused by field name: it is not well-formed text, and writing it
to disk would turn it into `?`.

| Field | Required | Limit | Rules |
|---|---|---|---|
| `text` | yes | 10,000 | Trimmed; blank or missing is refused. |
| `notes` | no | 20,000 | Trimmed; blank counts as absent. |
| `link` | no | 2,048 | See the link rules below. Blank counts as absent. |
| `app_name` | no | 80 | What your app calls itself. Trimmed, one line: a control character — including U+0080 to U+009F — or a line or paragraph separator (U+2028, U+2029) is refused. Blank counts as absent. **Not verified** — it is your app's word, so Jeeves stores it and never shows it: the name on the Capture is the one Android gives your app. |
| `id` | no | 512 | Your id for the item, used exactly as given. Blank is refused. With no `id`, every send makes a Capture. |

In `text` and `notes`, control characters other than newline, carriage return
and tab are removed before the blank and length checks; that includes U+0080 to
U+009F. An unknown field, or a value that is not a string, is refused by name,
so a typing mistake is visible.

`text` becomes the Capture's title. Over 500 characters the title is the first
500 and the whole text goes at the top of the notes, followed by a blank line
and your `notes`. The title is never cut inside a surrogate pair, so an emoji
that straddles the boundary is left out of the title; the whole text is in the
notes either way.

## Link rules

A link is stored so Jeeves can open it, so a link that could start a hidden app
component, read a private file or run script is refused. The same rules are
checked again when the user opens the link, because a link also reaches a device
by sync, export/import and the vault, which never pass the check below.

1. Every character is printable ASCII without spaces. Other characters must be
   percent-encoded, and an international host name must be in its `xn--` form.
2. The link parses as a URI and is absolute.
3. The scheme, in lower case, is not one of: `intent`, `android-app`,
   `android.resource`, `file`, `content`, `javascript`, `vbscript`, `data`,
   `blob`, `about`, `jar`.
4. `http` and `https` need a host and may not carry a user name or password, so
   `https://bank.com@evil.example` is refused.
5. Any other scheme is allowed, with or without an authority
   (`myapp:///item/5`). Chat and mail apps use their own — `slack:`, `tg:`,
   `mailto:`, `tel:`.

## Refusals

Nothing is shortened or dropped silently, and nothing is stored in part: one bad
field refuses the whole send.

| Exception | When |
|---|---|
| `IllegalArgumentException` | A field is unknown, is not a string, is missing, is blank, is over its limit or has an unpaired surrogate; the link breaks a rule; the address is not `…/inbox`. |
| `IllegalStateException` | Your app already has 1,000 sends waiting for Jeeves to be opened, or the file could not be written. |
| `SecurityException` | Android names no calling package. |

A refusal message names the field and never repeats its value. Android throws
`IllegalArgumentException` for an unknown address, which is also what you get
when Jeeves is not installed.

An accepted insert returns the address it was given, whether or not your `id`
was seen before, so a sender learns nothing about the Inbox.

## Calling it

Off the main thread — the insert writes a file.

```kotlin
import android.content.ContentValues
import android.content.Context
import android.net.Uri

fun pushCapture(context: Context, text: String, itemId: String, link: String?) {
    val values = ContentValues().apply {
        put("text", text)
        put("id", itemId)
        put("app_name", "Mail Watcher")
        if (link != null) put("link", link)
    }
    try {
        context.contentResolver.insert(
            Uri.parse("content://loonyb.in.jeeves.captures/inbox"),
            values,
        )
    } catch (error: IllegalArgumentException) {
        // A field was refused, or Jeeves is not installed.
    } catch (error: IllegalStateException) {
        // Jeeves' queue for this app is full; try again after the user opens Jeeves.
    }
}
```

## From `adb`

The colon in the link is escaped because the `content` tool splits on colons.

```sh
adb shell "content insert --uri content://loonyb.in.jeeves.captures/inbox --bind text:s:'Reply to Priya about the lease' --bind notes:s:'She needs an answer by Friday' --bind link:s:'https\://mail.example.com/m/123' --bind app_name:s:'Mail Watcher' --bind id:s:'m-123'"
```

A refused send prints `Error while accessing provider`. The `content` tool's exit
code is not reliable, so judge by its output.

The Capture is queued in the app's `files/share_inbox`. It lands in the Inbox at
once while Jeeves is running, and the next time Jeeves is opened otherwise.
