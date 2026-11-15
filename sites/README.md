# sites/

One Caddy snippet per registered project: `sites/<project>.caddy`.

Nothing here is committed. Each project keeps its snippet in its own repository
(usually `infra/prod/edge.caddy`) and its deploy script installs it with

```sh
/opt/edge/bin/edge install-snippet <project> edge.caddy
```

which validates the snippet, checks it only proxies to that project's containers,
and reloads Caddy without downtime. Never edit files here by hand on the server;
the next deploy overwrites them. Snippets of unregistered projects are moved to
`sites/.disabled/` by `bin/edge apply`.
