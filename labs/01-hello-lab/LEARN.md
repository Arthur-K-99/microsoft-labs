# Learn Lab 01: Meet the lifecycle

This lab teaches the lab tooling itself. Automation completes the tiny topology
because deployment is the subject of the exercise.

## Goal

Prove that your host can create, inspect, and remove a disposable lab.

## Do it

From an elevated PowerShell at the repository root:

```powershell
.\tools\Lab.ps1 Up 01-hello-lab -MediaRoot .\ISOs
.\tools\Lab.ps1 Status 01-hello-lab
```

Open Hyper-V Manager and find the `DC` and `Management` VMs.

## Check it

Confirm:

- both VMs are running;
- their names use the Lab 01 prefix; and
- `Status` recognizes the deployment.

**Question:** Which parts are reusable preparation, and which parts disappear
during cleanup?

## Reset

```powershell
.\tools\Lab.ps1 Cleanup 01-hello-lab
```

Run `Status` again and explain what remains.
