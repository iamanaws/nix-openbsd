import grammar = require("tree-sitter-json");

if (grammar.name !== "json" || !grammar.language ||
    !grammar.nodeTypeInfo.some(node => node.type === "document")) {
  throw new Error("Failed to load the installed JSON grammar");
}
