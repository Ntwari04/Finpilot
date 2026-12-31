# Message capture (forwarded money messages)

An iPhone Shortcuts automation sends a money message to the `receive-message` function with the person's private key.
The function saves a **pending** item (migration 025). The message text is not stored or logged. Balances change only
when the person confirms the item.

## Status
- Tested locally end to end with made-up messages. **Not live**: the hosted project has no migration 025, no function,
  and `sms_detection` is `false`.
- Understood: completed M-Money payments to a merchant, and their fee. Failed payments are ignored.
- Not yet (no examples): money received, money sent to a person, BK-Bank, RNIT, pairing moves between own accounts.
- **Open on the iPhone:** the automation runs, but in the notification test `Shortcut Input` came through empty. The
  message has to reach the request before this is useful.

## Going live (ask first: this changes the hosted project)
1. `npx supabase db push`
2. `npx supabase functions deploy receive-message --no-verify-jwt`
3. In the SQL editor: `update public.feature_flags set enabled = true where name = 'sms_detection';`
4. Build the app again, then create a key under Settings, Message capture.

To switch it off for everyone, set the flag back to `false`. One person turns it off with "Turn off capture".
