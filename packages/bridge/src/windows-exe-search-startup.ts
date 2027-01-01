import { disableWorkingDirectoryExeSearch } from "./windows-exe-search.js";

// Imported first by the entry points (cli.ts, index.ts), so the setting is in
// place before any other module loads: version.ts runs `git` while it loads.
//
// The Claude Agent SDK happens to set the same variable when it is imported.
// The Bridge sets it here, itself and first, so the lookups do not depend on
// that or on the order modules load in.
disableWorkingDirectoryExeSearch();
