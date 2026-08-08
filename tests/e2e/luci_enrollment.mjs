import { createRequire } from 'node:module'
import { mkdir } from 'node:fs/promises'

const [
	router,
	password,
	mode,
	enrollmentKeyId = '',
	outputRoot = '/tmp/easytier-pro-e2e-enrollment'
] = process.argv.slice(2)
const supportedModes = new Set([ 'recover', 'existing', 'shared', 'dedicated' ])
if (!router || !password || !supportedModes.has(mode) ||
	(mode === 'existing' && !/^[0-9a-f-]{36}$/.test(enrollmentKeyId))) {
	throw new Error('usage: node luci_enrollment.mjs ROUTER PASSWORD ' +
		'(recover|existing|shared|dedicated) [ENROLLMENT_KEY_ID] [OUTPUT_ROOT]')
}

const require = createRequire(import.meta.url)
const playwrightPath = process.env.PLAYWRIGHT_PATH ||
	'/data/project/easytier-console/node_modules/.pnpm/playwright@1.61.0/node_modules/playwright'
const { chromium } = require(playwrightPath)
const outputDir = `${outputRoot}/${router}-${mode}`
await mkdir(outputDir, { recursive: true })

function containsSecret(body) {
	return body.includes('"bootstrap_token"') ||
		body.includes('"access_token"') ||
		body.includes('"refresh_token"')
}

function findActivation(value) {
	if (!value || typeof value !== 'object') return null
	if (value.method === 'call' && Array.isArray(value.params) &&
		value.params[2] === 'workspace_activate') {
		return value.params[3] || {}
	}
	for (const child of Array.isArray(value) ? value : Object.values(value)) {
		const result = findActivation(child)
		if (result) return result
	}
	return null
}

function findRpcResult(value) {
	if (!value || typeof value !== 'object') return null
	if (Object.prototype.hasOwnProperty.call(value, 'ok')) return value
	for (const child of Array.isArray(value) ? value : Object.values(value)) {
		const result = findRpcResult(child)
		if (result) return result
	}
	return null
}

function activationFromRequest(request) {
	try {
		return findActivation(JSON.parse(request.postData() || 'null'))
	} catch {
		return null
	}
}

const browser = await chromium.launch({ headless: true })
const context = await browser.newContext({
	viewport: { width: 1440, height: 900 },
	ignoreHTTPSErrors: true,
	locale: 'en-US'
})
const page = await context.newPage()
const errors = []
const rpcBodies = []
page.on('pageerror', (error) => errors.push(`page: ${error.message}`))
page.on('console', (message) => {
	if (message.type() === 'error') errors.push(`console: ${message.text()}`)
})
page.on('response', async (response) => {
	if (!response.url().includes('/ubus/')) return
	try { rpcBodies.push(await response.text()) } catch {}
})

await page.goto(`http://${router}/cgi-bin/luci/`, { waitUntil: 'domcontentloaded' })
const username = page.locator('input[name="luci_username"]')
if (await username.count()) {
	await username.fill('root')
	const passwordInput = page.locator('input[name="luci_password"]')
	await passwordInput.fill(password)
	await passwordInput.press('Enter')
	await page.waitForFunction(() => !document.querySelector('input[name="luci_username"]'), null, {
		timeout: 15000
	})
}

errors.length = 0
await page.goto(`http://${router}/cgi-bin/luci/admin/vpn/easytier-pro/overview`, {
	waitUntil: 'domcontentloaded'
})
await page.getByRole('heading', { name: 'Finish setting up this router' }).waitFor({
	timeout: 20000
})
await page.getByRole('button', { name: 'Continue setup' }).click()
const selector = page.locator('#easytier-pro-enrollment-choice')
await selector.waitFor({ timeout: 20000 })
const availableChoices = await selector.locator('option').evaluateAll((options) =>
	options.map((option) => option.value))
const choice = mode === 'recover'
	? availableChoices.find((value) => value.startsWith('recover:'))
	: (mode === 'existing' ? `existing:${enrollmentKeyId}` : `${mode}:`)
if (!choice || !availableChoices.includes(choice))
	throw new Error(`enrollment choice ${choice || mode} is unavailable`)
const expectedKeyId = mode === 'recover' ? choice.slice('recover:'.length) :
	(mode === 'existing' ? enrollmentKeyId : '')
if (expectedKeyId &&
	!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(expectedKeyId)) {
	throw new Error(`enrollment choice contains an invalid key ID: ${expectedKeyId}`)
}
await selector.selectOption(choice)
await page.screenshot({ path: `${outputDir}/choice.png`, fullPage: true })

const activationResponsePromise = page.waitForResponse((response) =>
	response.url().includes('/ubus/') && Boolean(activationFromRequest(response.request())), {
	timeout: 90000
})
await page.getByRole('button', { name: 'Continue', exact: true }).click()
const activationResponse = await activationResponsePromise
const activation = activationFromRequest(activationResponse.request())
if (!activation || activation.enrollment_mode !== mode)
	throw new Error(`workspace activation used ${activation?.enrollment_mode || 'no mode'}`)
if ((activation.enrollment_key_id || '') !== expectedKeyId)
	throw new Error('workspace activation used the wrong enrollment key ID')

const responseBody = await activationResponse.text()
let rpcResult
try {
	rpcResult = findRpcResult(JSON.parse(responseBody))
} catch {
	throw new Error('workspace activation returned invalid JSON')
}
if (!rpcResult || rpcResult.ok !== true)
	throw new Error(`workspace activation failed: ${responseBody}`)

await page.waitForTimeout(1000)
await page.screenshot({ path: `${outputDir}/result.png`, fullPage: true })
if (errors.length) throw new Error(errors.join('; '))
if (rpcBodies.some(containsSecret))
	throw new Error('LuCI RPC exposed a router-side secret')

console.log(JSON.stringify({
	router,
	mode,
	enrollmentKeyId: activation.enrollment_key_id || '',
	workspaceId: rpcResult.workspace_id,
	machineId: rpcResult.machine_id,
	ok: true
}))
await context.close()
await browser.close()
