# Learning model

This repository exists to help the learner build Microsoft infrastructure, not
to display infrastructure that automation already built.

## The boundary

Each lab separates two kinds of work:

| Foundation owned by automation | Lesson owned by the learner |
|---|---|
| Validate media and host prerequisites | Configure the technology named in the learning objective |
| Create parent disks, VMs, switches, and basic addressing | Make the design choices the lesson is teaching |
| Create the disposable forest and its basic DNS/DHCP services when they are prerequisites | Create and link lesson GPOs, delegation, policies, subscriptions, roles, or security settings |
| Join prerequisite computers to the domain | Use the native GUI and PowerShell tools an administrator would use |
| Generate lab-only credentials and provide a safe way to use them | Predict, inspect, explain, break, diagnose, and repair the resulting behavior |
| Stage required media and install tools that are not themselves the lesson | Record evidence and decide whether the result is correct |
| Provide foundation health checks, checkpoints, reset, cleanup, and redeployment | Complete the exercise and restore it through the documented learner workflow |

The test is simple:

> If a task is named in the lab's learning objectives, deployment must not do
> that task for the learner.

For example, a Windows LAPS lab may automatically create a domain, join a
client, and make the management tools available. The learner extends the LAPS
schema, delegates permissions, creates and links the policy, applies it,
retrieves or rotates a password, and diagnoses failures.

## Engineering and everyday operations

A lab must distinguish building a service from operating it. PowerShell is
often the best engineering interface for precise, repeatable configuration and
evidence, but it is not automatically the normal interface for every
administrator or help-desk workflow.

When a Microsoft technology has a commonly used operational GUI or portal, the
lesson must include a **day-two operations** exercise after the underlying
configuration works. That exercise must:

- name the real operational role, such as help desk, server administrator,
  endpoint engineer, or security analyst;
- use the native console, portal, or other interface that role normally uses;
- perform a representative routine task against the learner-built system;
- identify the least-privilege role or delegation required;
- show the expected visible result and the relevant audit or evidence path;
  and
- explain when PowerShell, an API, or automation becomes preferable at scale.

The GUI is not a decorative screenshot tour. The learner must use it to
operate the system and connect what it displays to the policy, permissions,
and state created earlier. Conversely, a lab should not force a GUI workflow
when the authentic day-to-day interface is a shell, API, or code review.

## Allowed automation

Automation should remove waiting, repetition, and irrelevant setup. It may:

- create a known-good prerequisite topology;
- configure only the minimum networking and identity foundation required to
  begin the lesson;
- install prerequisite consoles, modules, or local media;
- generate random disposable credentials so the learner does not invent or
  reuse passwords;
- verify that the foundation is healthy;
- create a clearly named starting checkpoint;
- reset the environment to that checkpoint; and
- cleanly remove or rebuild the lab.

A later lab may inherit a technology taught by an earlier lab as prerequisite
state. Its README must identify that state as inherited foundation and link to
the earlier lesson. Automation must never silently introduce a concept that the
learner has not yet built or that the current lab claims to teach.

## Prohibited automation

Deployment and foundation hooks must not:

- complete a current learning objective;
- pre-create the GPO, delegation, role, policy, subscription, certificate,
  security control, or application configuration the learner is meant to
  create;
- silently repair a learner mistake during an exercise;
- turn a failed exercise into a passing one;
- replace native administration practice with an opaque orchestration script;
  or
- call a fully configured demonstration a hands-on lab.

Complex configuration automation still belongs in the curriculum, but only
after the learner has built and understood the same system manually. At that
point, automating it can be the stated objective of a dedicated automation
exercise.

## Hooks and tests

`scripts\Configure.ps1`, when present, is a **foundation hook**. It may prepare
prerequisites and prove readiness, but it must stop before the first learner
task.

`tests\Test-Lab.ps1` is observational. It may:

- verify the deployed foundation before the lesson;
- report which learner outcomes are present or missing;
- provide evidence for a completed exercise; and
- create a harmless, explicitly documented test event when observation
  requires one.

It must not remediate the result. A failed check should explain what to inspect
next, not configure the missing control.

Reset is a separate, explicit learner action. It may revert a checkpoint or
remove exercise-owned state, but it must not run automatically as part of a
test.

## Documentation contract

Every lab README must state:

1. what automation prepares;
2. the exact starting state;
3. what the learner will configure;
4. what automation intentionally does not configure;
5. how to reach the starting environment safely; and
6. how to reset it.

Every `LEARN.md` must:

- begin with one small task;
- explain why the task matters before giving commands;
- use native tools first;
- include a day-two operations section using the interface normally used by
  the administrator or help-desk role, when one exists;
- distinguish implementation, routine operation, and troubleshooting;
- ask for a prediction and an observation;
- include a read-only check;
- provide hints in layers instead of immediately giving the answer;
- include one deliberate break/fix after the normal path works; and
- end with a short explanation in the learner's own words.

The operator README may be detailed. The learner path must remain calm,
sequential, and usable without reading the reference manual first.

## Review gate for new labs

A new lab is not ready when it merely deploys. It is ready when:

- `Up` reliably reaches the declared starting state;
- the first learner task has not already been completed;
- foundation tests pass without changing guest state;
- the learner can complete the objective through documented native steps;
- the learner operates the completed system through the role-appropriate
  everyday interface;
- outcome tests distinguish incomplete, correct, and deliberately broken
  states;
- reset returns to the same starting state; and
- the learner can explain what they changed and why it worked.

If deployment produces the final answer, the automation boundary is wrong.
