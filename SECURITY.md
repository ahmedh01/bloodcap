# Security

## Report a problem

Please do not open a public issue. [Report it privately on GitHub](https://github.com/ahmedh01/bloodcap/security/advisories/new)
instead. Say what could go wrong, how to make it happen, and which commit and macOS version you used.

BloodCap is a small project, so there is no promised reply time, and there is no bug bounty.

## Which versions get fixes

Only the latest code on `main`.

## What matters most

BloodCap can record the screen and the microphone. These are especially worth reporting:

- a recording that starts without the user asking for it or being able to see it
- an AI agent recording while "Let AI agents start and stop recordings" is off
- a project file or an agent request that reads, changes or deletes files it should not
