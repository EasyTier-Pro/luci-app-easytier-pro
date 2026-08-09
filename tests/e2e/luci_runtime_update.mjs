import { createRequire } from 'node:module'
import { mkdir } from 'node:fs/promises'

const [ router, password, outputRoot = '/tmp/easytier-pro-e2e-update' ] = process.argv.slice(2)
if (!router || !password)
	throw new Error('usage: node luci_runtime_update.mjs ROUTER PASSWORD [OUTPUT_ROOT]')

const require = createRequire(import.meta.url)
const playwrightPath = process.env.PLAYWRIGHT_PATH ||
	'/data/project/easytier-console/node_modules/.pnpm/playwright@1.61.0/node_modules/playwright'
const { chromium } = require(playwrightPath)
const outputDir = `${outputRoot}/${router}`
await mkdir(outputDir, { recursive: true })

function requestCalls(request, method) {
	return request.url().includes('/ubus/') &&
		(request.postData() || '').includes(`"${method}"`)
}

function findDownloadStatus(value) {
	if (!value || typeof value !== 'object') return null
	if ([ 'idle', 'running', 'completed', 'failed' ].includes(value.state) &&
		Object.hasOwn(value, 'percent')) return value
	for (const child of Array.isArray(value) ? value : Object.values(value)) {
		const result = findDownloadStatus(child)
		if (result) return result
	}
	return null
}

function findOperationResult(value) {
	if (!value || typeof value !== 'object') return null
	if (Object.hasOwn(value, 'ok')) return value
	for (const child of Array.isArray(value) ? value : Object.values(value)) {
		const result = findOperationResult(child)
		if (result) return result
	}
	return null
}

async function login(page) {
	await page.goto(`http://${router}/cgi-bin/luci/`, { waitUntil: 'domcontentloaded' })
	const username = page.locator('input[name="luci_username"]')
	if (!await username.count()) return
	await username.waitFor({ state: 'visible', timeout: 15000 })
	await username.fill('root')
	await page.locator('input[name="luci_password"]').fill(password)
	await page.locator('input[name="luci_password"]').press('Enter')
	for (let attempt = 0; attempt < 150; attempt += 1) {
		const cookies = await page.context().cookies()
		if (cookies.some((cookie) => cookie.name.startsWith('sysauth'))) {
			await page.waitForFunction(() => !document.querySelector('input[name="luci_username"]'),
				null, { timeout: 15000 })
			return
		}
		await page.waitForTimeout(100)
	}
	throw new Error('LuCI login did not create a session cookie')
}

async function readOverviewStatus(page) {
	const responsePromise = page.waitForResponse((response) =>
		requestCalls(response.request(), 'download_status'), { timeout: 20000 })
	await page.goto(`http://${router}/cgi-bin/luci/admin/vpn/easytier-pro/overview`, {
		waitUntil: 'domcontentloaded'
	})
	await page.waitForFunction(() => !document.querySelector('#view > .spinning'), null, {
		timeout: 20000
	})
	const response = await responsePromise
	const status = findDownloadStatus(await response.json())
	if (!status) throw new Error('download_status response is missing its state')
	return status
}

async function assertLayout(page, label) {
	const metrics = await page.evaluate(() => ({
		viewportWidth: innerWidth,
		documentWidth: document.documentElement.scrollWidth,
		viewRight: Math.round(document.querySelector('#view')?.getBoundingClientRect().right || 0)
	}))
	if (metrics.documentWidth > metrics.viewportWidth + 1 ||
		metrics.viewRight > metrics.viewportWidth + 1) {
		throw new Error(`${label}: horizontal overflow ${JSON.stringify(metrics)}`)
	}
	return metrics
}

const browser = await chromium.launch({ headless: true })
const context = await browser.newContext({
	viewport: { width: 1440, height: 900 },
	ignoreHTTPSErrors: true,
	locale: 'en-US'
})
const page = await context.newPage()
const errors = []
let phase = 'login'
page.on('pageerror', (error) => errors.push(`page: ${error.message}`))
page.on('console', (message) => {
	if (message.type() === 'error') {
		const location = message.location()
		errors.push(`console during ${phase}: ${message.text()} (${location.url || 'unknown URL'})`)
	}
})
page.on('response', (response) => {
	if (response.status() >= 400) {
		const request = response.request()
		errors.push(`http during ${phase}: ${request.method()} ${response.status()} ${request.resourceType()} ${response.url()}`)
	}
})

await login(page)
errors.length = 0
phase = 'initial overview'
await readOverviewStatus(page)
await page.getByText('Technical details and maintenance', { exact: true }).click()
const updateButton = page.getByRole('button', { name: 'Update EasyTier', exact: true })
await updateButton.waitFor({ state: 'visible', timeout: 15000 })
const startResponsePromise = page.waitForResponse((response) =>
	requestCalls(response.request(), 'download_start'), { timeout: 20000 })
const startedAt = Date.now()
phase = 'update start'
await updateButton.click()
const startResponse = await startResponsePromise
const startRequestMs = Date.now() - startedAt
const startResult = findOperationResult(await startResponse.json())
if (!startResponse.ok() || !startResult?.ok)
	throw new Error(`download_start failed: ${JSON.stringify(startResult)}`)
if (startRequestMs >= 15000)
	throw new Error(`download_start blocked LuCI for ${startRequestMs}ms`)

let status = null
let sawRunning = false
let mobileLayout = null
phase = 'update polling'
for (let attempt = 0; attempt < 180; attempt += 1) {
	await page.waitForTimeout(1000)
	status = await readOverviewStatus(page)
	if (status.state === 'failed')
		throw new Error(`runtime update failed: ${JSON.stringify(status)}`)
	if (status.state === 'running') {
		sawRunning = true
		if (!mobileLayout) {
			await page.setViewportSize({ width: 390, height: 844 })
			status = await readOverviewStatus(page)
			await page.locator('progress[aria-label="Update progress"]').waitFor({
				state: 'visible', timeout: 15000
			})
			mobileLayout = await assertLayout(page, 'mobile/runtime-update')
			await page.screenshot({ path: `${outputDir}/mobile-progress.png`, fullPage: true })
			await page.setViewportSize({ width: 1440, height: 900 })
		}
	}
	if (status.state === 'completed') break
}

if (!sawRunning) throw new Error('runtime update never exposed background progress')
if (status?.state !== 'completed')
	throw new Error(`runtime update did not finish: ${JSON.stringify(status)}`)
if (!/^v?[0-9]+\.[0-9]+\.[0-9]+/.test(status.version || ''))
	throw new Error(`completed update has an invalid version: ${status.version || ''}`)

phase = 'completed overview'
await page.getByText('Technical details and maintenance', { exact: true }).click()
const details = await page.locator('details').filter({
	hasText: 'Technical details and maintenance'
}).innerText()
if (!details.includes((status.version || '').replace(/^v/, '')))
	throw new Error(`overview does not show installed version ${status.version}`)
const desktopLayout = await assertLayout(page, 'desktop/runtime-update-complete')
await page.screenshot({ path: `${outputDir}/desktop-complete.png`, fullPage: true })

if (errors.length) throw new Error(errors.join('\n'))
await browser.close()
console.log(JSON.stringify({
	router,
	version: status.version,
	startRequestMs,
	mobileLayout,
	desktopLayout
}))
