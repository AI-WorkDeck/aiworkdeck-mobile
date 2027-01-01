import { cloudCanWrite, cloudNoticeKey } from './cloud-access'
import { backupConsent, billingEntry, setBackupConsent, getSession, type BackupConsent } from './api'
import { t } from './i18n'
import { maintenanceText } from './maintenance'

let promptSession: string | null = null
/** No local grant: only a saved server decision authorizes backup and later offline retrieval. */
export async function chooseBackupConsent(current: BackupConsent): Promise<BackupConsent> {
  const session = getSession()
  const entry = cloudCanWrite(current) ? 'open' : await billingEntry()
  if (session !== getSession()) throw new Error(t('backup.error'))
  const { confirm } = await wx.showModal({
    title: t('backup.title'),
    content: t('backup.message') + (cloudCanWrite(current) ? '' : '\n\n' + t(cloudNoticeKey(current, 'backup.subscriptionRequired', entry))),
    showCancel: cloudCanWrite(current),
    confirmText: t(cloudCanWrite(current) ? 'backup.enable' : 'backup.decline'),
    cancelText: t('backup.decline'),
  })
  if (session !== getSession()) throw new Error(t('backup.error'))
  return setBackupConsent(cloudCanWrite(current) && confirm)
}
export async function promptBackupOnFirstUse(): Promise<void> {
  const session = getSession()
  if (!session || promptSession === session) return
  promptSession = session
  try {
    const current = await backupConsent()
    if (session !== getSession()) return
    if (!current.decided && cloudCanWrite(current)) await chooseBackupConsent(current)
  } catch {
    if (session === getSession()) wx.showToast({ icon: 'none', title: maintenanceText() || t('backup.error') })
  } finally { if (promptSession === session) promptSession = null }
}
