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
const expectSlowActivation = process.env.EXPECT_SLOW_ACTIVATION === '1'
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

function activationFromRequest(request) {
	try {
		return findActivation(JSON.parse(request.postData() || 'null'))
	} catch {
		return null
	}
}

async function assertPageLayout(page, label) {
	const metrics = await page.evaluate(() => {
		const view = document.querySelector('#view')
		const viewRect = view?.getBoundingClientRect()
		return {
			viewportWidth: innerWidth,
			documentWidth: document.documentElement.scrollWidth,
			viewLeft: Math.round(viewRect?.left || 0),
			viewRight: Math.round(viewRect?.right || 0),
			themeHeaderCollisions: view?.querySelectorAll('header').length || 0
		}
	})
	if (metrics.documentWidth > metrics.viewportWidth + 1)
		throw new Error(`${label}: horizontal overflow ${metrics.documentWidth}/${metrics.viewportWidth}`)
	if (metrics.viewLeft < -1 || metrics.viewRight > metrics.viewportWidth + 1)
		throw new Error(`${label}: view is outside the viewport`)
	if (metrics.themeHeaderCollisions)
		throw new Error(`${label}: plugin content contains a theme header`)
	return metrics
}

async function waitForPaintedModal(page) {
	await page.waitForFunction(() => {
		const overlay = document.querySelector('#modal_overlay')
		return overlay && Number.parseFloat(getComputedStyle(overlay).opacity) >= 0.99
	}, null, { timeout: 5000 })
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
let connectionStatusRequests = 0
page.on('pageerror', (error) => errors.push(`page: ${error.message}`))
page.on('console', (message) => {
	if (message.type() === 'error') errors.push(`console: ${message.text()}`)
})
page.on('response', async (response) => {
	if (!response.url().includes('/ubus/')) return
	try { rpcBodies.push(await response.text()) } catch {}
})
page.on('request', (request) => {
	try {
		const value = JSON.parse(request.postData() || 'null')
		if (findActivation(value)) return
		const serialized = JSON.stringify(value)
		if (serialized.includes('connection_change_status')) connectionStatusRequests += 1
	} catch {}
})

await page.goto(`http://${router}/cgi-bin/luci/`, { waitUntil: 'domcontentloaded' })
const username = page.locator('input[name="luci_username"]')
if (await username.count()) {
	await username.waitFor({ state: 'visible', timeout: 15000 })
	await username.fill('root')
	const passwordInput = page.locator('input[name="luci_password"]')
	await passwordInput.fill(password)
	await passwordInput.press('Enter')
	let authenticated = false
	for (let attempt = 0; attempt < 150; attempt += 1) {
		const cookies = await page.context().cookies()
		if (cookies.some((cookie) => cookie.name.startsWith('sysauth'))) {
			authenticated = true
			break
		}
		await page.waitForTimeout(100)
	}
	if (!authenticated) throw new Error('LuCI login did not create a session cookie')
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
await waitForPaintedModal(page)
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

connectionStatusRequests = 0
const activationResponsePromise = page.waitForResponse((response) =>
	response.url().includes('/ubus/') && Boolean(activationFromRequest(response.request())), {
	timeout: 90000
})
const activationStartedAt = Date.now()
await page.getByRole('button', { name: 'Continue', exact: true }).click()
const activationResponse = await activationResponsePromise
const activationRequestMs = Date.now() - activationStartedAt
const activation = activationFromRequest(activationResponse.request())
if (!activation || activation.enrollment_mode !== mode)
	throw new Error(`workspace activation used ${activation?.enrollment_mode || 'no mode'}`)
if ((activation.enrollment_key_id || '') !== expectedKeyId)
	throw new Error('workspace activation used the wrong enrollment key ID')
if (!activationResponse.ok())
	throw new Error(`workspace activation returned HTTP ${activationResponse.status()}`)
if (activationRequestMs >= 15000)
	throw new Error(`workspace activation blocked the LuCI RPC for ${activationRequestMs}ms`)

await page.locator('#easytier-pro-connection-change-progress').waitFor({ timeout: 15000 })
let slowLayout = null
if (expectSlowActivation) {
	await page.setViewportSize({ width: 390, height: 844 })
	await page.goto(`http://${router}/cgi-bin/luci/admin/vpn/easytier-pro/overview`, {
		waitUntil: 'domcontentloaded'
	})
	await page.locator('#easytier-pro-connection-change-progress').waitFor({ timeout: 15000 })
	slowLayout = await assertPageLayout(page, 'mobile/background-activation')
	await page.screenshot({ path: `${outputDir}/mobile-background-progress.png`, fullPage: true })
	await page.setViewportSize({ width: 1440, height: 900 })
}
let outcome = ''
for (let attempt = 0; attempt < 120; attempt += 1) {
	await page.waitForTimeout(1000)
	await page.goto(`http://${router}/cgi-bin/luci/admin/vpn/easytier-pro/overview`, {
		waitUntil: 'domcontentloaded'
	})
	await page.waitForFunction(() => !document.querySelector('#view > .spinning'), null, {
		timeout: 20000
	})
	outcome = await page.locator('#view').innerText()
	if (outcome.includes('Setup needs attention'))
		throw new Error(`workspace activation failed: ${outcome}`)
	if (!outcome.includes('Finish setting up this router') &&
		!outcome.includes('Preparing this router')) break
}
if (outcome.includes('Finish setting up this router'))
	throw new Error('workspace activation did not persist an enrollment key')
if (outcome.includes('Preparing this router'))
	throw new Error('workspace activation did not finish within 120 seconds')
if (connectionStatusRequests === 0)
	throw new Error('the browser did not poll background connection progress')
const completionMs = Date.now() - activationStartedAt
if (expectSlowActivation && completionMs < 30000)
	throw new Error(`the slow-start scenario completed too early (${completionMs}ms)`)
await page.screenshot({ path: `${outputDir}/result.png`, fullPage: true })
if (errors.length) throw new Error(errors.join('; '))
if (rpcBodies.some(containsSecret))
	throw new Error('LuCI RPC exposed a router-side secret')

console.log(JSON.stringify({
	router,
	mode,
	enrollmentKeyId: activation.enrollment_key_id || '',
	workspaceId: activation.workspace_id,
	activationRequestMs,
	completionMs,
	connectionStatusRequests,
	slowLayout,
	ok: true
}))
await context.close()
await browser.close()
