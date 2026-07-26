# Learn: __LABNAME__

Use this file after the lab deploys. The README is for running the lab; this
file is for doing the work yourself with guidance.

## Starting point

Automation has already:

- _list the boring prerequisite state_.

Automation has intentionally **not**:

- _name the lesson outcome that is still absent_.

Run the read-only foundation check:

```powershell
.\tools\Lab.ps1 Test __LABNAME__ -MediaRoot C:\LabSources
```

Stop if the foundation check fails. Do not begin the exercise on a broken
starting environment.

## Lesson 1: _one small learner-owned task_

**Goal:** _one plain-language outcome_

**Why:** _why an administrator needs this_

**Before you change it:** Predict what the read-only check will show.

**Do it:** Use _the native console or cmdlet_. Give one step at a time and
explain consequential choices. Do not hide the task behind a repository
configuration script.

**Check it:** _one read-only command or console view_

**Explain it:** _one short question the learner answers in their own words_

<details>
<summary>Hint 1</summary>

_Point to the right tool or log without giving the complete answer._

</details>

<details>
<summary>Hint 2</summary>

_Show the smallest corrective step._

</details>

## Operate it like an administrator

**Role:** _Name the real day-two role: help desk, server administrator,
endpoint engineer, identity engineer, security analyst, or another operator._

**Routine task:** _Use the GUI, portal, console, shell, or API that this role
normally uses. Examples include retrieving one device credential, approving a
request, reviewing an alert, adding a user, checking a deployment, or
initiating a supported rotation._

Document one click or command at a time, the least-privilege access required,
the expected visible result, and where the operation is audited. Connect this
workflow back to the policy and delegation the learner configured.

Explain when PowerShell or automation is preferred for bulk operations and
when the everyday interface is more appropriate for a single request. Do not
substitute a screenshot tour for an operation the learner performs.

## Break and repair

After the normal path works, make one safe, reversible mistake. Predict the
symptom, observe the evidence, diagnose it, and repair it with the same native
tools.

The lab test may confirm the result. It must not perform the repair.

## Reset

Use the lab's explicit reset/checkpoint command to return to the documented
starting point. Do not use `Test` as a reset command.

## If deployment stops

Deployment failures happen before the learner exercise. From the repository
root, run `Status` and use the recovery command it reports. For a trusted
foundation-hook failure, the usual command is:

```powershell
.\tools\Lab.ps1 Up __LABNAME__ -MediaRoot C:\LabSources -Incremental
```

## Done

You are done when you can answer:

- What did I configure?
- Why did I choose that scope or setting?
- What evidence proves it works?
- What failure did I diagnose?
- How would I reset or rebuild it?
