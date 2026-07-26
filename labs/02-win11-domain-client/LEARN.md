# Learn Lab 02: Understand the foundation

Lab 02 automates the setup future lessons should not repeat: a domain
controller, basic DNS/DHCP, a management server, and a joined Windows 11
client.

It does not configure LAPS, security baselines, administrative tiers, PKI, or
event forwarding.

## Goal

Recognize the healthy starting environment later labs will inherit.

## Do it

```powershell
.\tools\Lab.ps1 Up 02-win11-domain-client -MediaRoot .\ISOs
.\tools\Lab.ps1 Test 02-win11-domain-client -MediaRoot .\ISOs
.\tools\Lab.ps1 Status 02-win11-domain-client
```

Find `DC`, `Management`, and `Client01` in Hyper-V Manager.

## Think

- Why is domain creation automated here?
- Which later lesson would be ruined if its final policy were also automated?
- What must be healthy before you begin changing Group Policy?

## Done

You are finished when you can explain why domain join is foundation work while
a LAPS policy is learner-owned work.
