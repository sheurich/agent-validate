---
name: link-in-fenced-code
description: Use when testing that markdown links inside fenced code blocks and links with titles are handled properly.
---

# Link in Fenced Code Skill

See [this file](./SKILL.md "Self reference") for a valid local link with an optional title, and [editor](vscode://file/example) for a non-http URI scheme.

```markdown
Example link inside a backtick fenced block: [fake](./does-not-exist.md)
~~~
Still inside the backtick fence: [still fake](./still-missing.md)
```

````markdown
Nested fence example:
```text
[nested fake](./nested-missing.md)
```
Still inside the 4-backtick fence: [outer fake](./outer-missing.md)
````

~~~markdown
Example link inside a tilde fenced block: [also fake](../nope/missing.md)
~~~
