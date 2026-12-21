# BEE-101: Only require the app lock while blocking is on

- [x] Add an opt-in setting, off by default, that survives updates from older versions
- [x] Skip the breathing pause and PIN/password/Face ID when blocking is off
- [x] Keep the app covered until the blocking state is known; stay locked if it can't be read
- [x] Unit tests
- [ ] On a phone: setting on, blocking on, the lock appears (including after a cold launch)
- [ ] On a phone: setting on, blocking off, the app opens straight away
