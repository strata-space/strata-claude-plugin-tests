import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

// Checkout of strata-space/strata-claude-plugin under test. CI sets
// PLUGIN_ROOT to ./plugin; locally it defaults to a sibling clone.
export const PLUGIN = process.env.PLUGIN_ROOT
  ? pathToFileURL(`${resolve(process.env.PLUGIN_ROOT)}/`)
  : new URL('../../../strata-claude-plugin/', import.meta.url);
