import { createRequire } from 'node:module'
import { mkdir } from 'node:fs/promises'

const [ router, password, state, outputRoot = '/tmp/easytier-pro-e2e' ] = process.argv.slice(2)
if (!router || !password || !state)
	throw new Error('usage: node luci_pages.mjs ROUTER PASSWORD STATE [OUTPUT_ROOT]')

const require = createRequire(import.meta.url)
const playwrightPath = process.env.PLAYWRIGHT_PATH ||
	'/data/project/easytier-console/node_modules/.pnpm/playwright@1.61.0/node_modules/playwright'
const { chromium } = require(playwrightPath)
const outputDir = `${outputRoot}/${state}`
await mkdir(outputDir, { recursive: true })

const routes = [ 'overview', 'networks', 'settings', 'logs' ]
const viewports = [
	{ name: 'desktop', width: 1440, height: 900 },
	{ name: 'mobile', width: 390, height: 844 }
]
const browser = await chromium.launch({ headless: true })

for (const viewport of viewports) {
	const context = await browser.newContext({
		viewport: { width: viewport.width, height: viewport.height },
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

	for (const route of routes) {
		errors.length = 0
		await page.goto(`http://${router}/cgi-bin/luci/admin/vpn/easytier-pro/${route}`, {
			waitUntil: 'domcontentloaded'
		})
		await page.waitForFunction(() => !document.querySelector('#view > .spinning'), null, {
			timeout: 20000
		})
		await page.waitForFunction(() => !document.querySelector('#view .spinning'), null, {
			timeout: 30000
		}).catch(() => {})

		const metrics = await page.evaluate(() => {
			const view = document.querySelector('#view')
			const viewRect = view?.getBoundingClientRect()
			const tables = Array.from(view?.querySelectorAll('table.table') || [])
			return {
				title: view?.querySelector('h1, h2')?.textContent?.trim() || '',
				viewportWidth: innerWidth,
				documentWidth: document.documentElement.scrollWidth,
				viewLeft: Math.round(viewRect?.left || 0),
				viewRight: Math.round(viewRect?.right || 0),
				themeHeaderCollisions: view?.querySelectorAll('header').length || 0,
				invalidTableRows: tables.reduce((count, table) => count +
					Array.from(table.querySelectorAll('tr')).filter((row) => !row.classList.contains('tr')).length, 0),
				invalidTableCells: tables.reduce((count, table) => count +
					Array.from(table.querySelectorAll('th, td')).filter((cell) =>
						!cell.classList.contains(cell.tagName === 'TH' ? 'th' : 'td')).length, 0)
			}
		})

		if (!metrics.title) throw new Error(`${viewport.name}/${route}: page has no heading`)
		if (metrics.documentWidth > metrics.viewportWidth + 1)
			throw new Error(`${viewport.name}/${route}: horizontal overflow ${metrics.documentWidth}/${metrics.viewportWidth}`)
		if (metrics.viewLeft < -1 || metrics.viewRight > metrics.viewportWidth + 1)
			throw new Error(`${viewport.name}/${route}: view is outside the viewport`)
		if (metrics.themeHeaderCollisions)
			throw new Error(`${viewport.name}/${route}: plugin content contains a theme header`)
		if (metrics.invalidTableRows || metrics.invalidTableCells)
			throw new Error(`${viewport.name}/${route}: table is missing LuCI responsive classes`)
		if (errors.length)
			throw new Error(`${viewport.name}/${route}: ${errors.join('; ')}`)

		await page.screenshot({
			path: `${outputDir}/${viewport.name}-${route}.png`,
			fullPage: true
		})
		console.log(JSON.stringify({ state, viewport: viewport.name, route, metrics }))
	}

	if (rpcBodies.some((body) =>
		body.includes('"bootstrap_token"') ||
		body.includes('"access_token"') ||
		body.includes('"refresh_token"')))
		throw new Error(`${viewport.name}: LuCI RPC exposed a router-side secret`)
	await context.close()
}

await browser.close()
