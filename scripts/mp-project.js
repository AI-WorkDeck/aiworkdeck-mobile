// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
// App id and upload key of the brand (AWD_BRAND_DIR, else the default brand) for mp-upload.js and check-mp-package.cjs.
const { execFileSync } = require('child_process')
const fs = require('fs')
const os = require('os')
const path = require('path')

const root = path.resolve(__dirname, '..')

function mpProject() {
  execFileSync(process.execPath, [path.join(root, 'contract/tools/gen.mjs'), '--brand'], { stdio: 'inherit' })
  const config = path.join(root, 'project.config.json')
  if (!fs.existsSync(config)) throw new Error('This brand has no mini program: set ids.miniprogram.appId in its brand.json')
  const { dataDirName } = require('../.brand-kit/brand/tools/lib/brand.cjs').loadBrand().brand.ids
  return {
    appid: JSON.parse(fs.readFileSync(config, 'utf8')).appid,
    keyPath: process.env.MP_UPLOAD_KEY || path.join(os.homedir(), dataDirName, 'mp-upload-key.pem'),
  }
}

module.exports = { root, mpProject }
