import { execFileSync } from 'child_process';
import path from 'path';
import { appTasks } from '@ohos/hvigor-ohos-plugin';

// Name, colours and the other brand values (AWD_BRAND_DIR, else the default brand) go to files that git ignores.
execFileSync('node', [path.resolve(__dirname, '../contract/tools/gen.mjs'), '--brand'], { stdio: 'inherit' });

export default {
  system: appTasks, /* Built-in plugin of Hvigor. It cannot be modified. */
  plugins: []       /* Custom plugin to extend the functionality of Hvigor. */
}
