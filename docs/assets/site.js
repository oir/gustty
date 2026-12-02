window.$docsify = {
  name:
    '<img src="assets/gustty.svg" alt="" width="44" height="44">' +
    "<span>Gustty<small>Documentation</small></span>",
  nameLink: "#/",
  pageTitleFormatter: () => "Gustty docs",
  loadSidebar: true,
  subMaxLevel: 2,
  collapsibleSidebarGroups: true,
  collapseSidebarGroups: false,
  auto2top: true,
  relativePath: true,
  routerMode: "hash",
  notFoundPage: "_404.md",
  externalLinkTarget: "_self",
  alias: {
    "/.*/_sidebar.md": "/_sidebar.md",
  },
  search: {
    insertAfter: ".app-name",
    paths: "auto",
    depth: 3,
    namespace: "gustty-docs-v1",
    placeholder: "Search the docs",
    noData: "No matching pages.",
    resultSource: "page",
  },
  copyCode: {
    buttonText: "Copy",
    errorText: "Select and copy",
    successText: "Copied",
  },
};
