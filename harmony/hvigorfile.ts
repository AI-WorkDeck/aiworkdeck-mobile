import { execFileSync } from 'child_process';
import fs from 'fs';
import path from 'path';
import { appTasks } from '@ohos/hvigor-ohos-plugin';

// Name, colours and the other brand values (AWD_BRAND_DIR, else the default brand) go to files that git ignores.
execFileSync('node', [path.resolve(__dirname, '../contract/tools/gen.mjs'), '--brand'], { stdio: 'inherit' });
if (!fs.existsSync(path.resolve(__dirname, 'AppScope/app.json5'))) throw new Error('This brand has no HarmonyOS app: set ids.harmony.bundleName in its brand.json');

export default {
  system: appTasks, /* Built-in plugin of Hvigor. It cannot be modified. */
  plugins: []       /* Custom plugin to extend the functionality of Hvigor. */
}
