# SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
# Team, bundle id and provisioning profile names of the brand (AWD_BRAND_DIR, else the default brand).
require "json"

def brand_ios
  root = File.expand_path("..", __dir__)
  ok = system("node", File.join(root, "contract/tools/gen.mjs"), "--brand", out: File::NULL)
  raise "contract/tools/gen.mjs --brand failed" unless ok
  JSON.parse(File.read(File.join(root, "ios/Generated/ios.json")))
end
