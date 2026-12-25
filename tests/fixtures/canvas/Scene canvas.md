---
tldr-dg: true
---


```json !!!_START_OF_TLDRAW_DG_DATA__DO_NOT_CHANGE_THIS_PHRASE_!!!
{
	"meta": {
		"uuid": "5a6b7c8d-9e0f-4a1b-8c2d-3e4f5a6b7c8d",
		"plugin-version": "1.5.2",
		"tldraw-version": "3.14.2"
	},
	"raw": {
		"tldrawFileFormatVersion": 1,
		"schema": {
			"schemaVersion": 2,
			"sequences": {
				"com.tldraw.store": 4,
				"com.tldraw.asset": 1,
				"com.tldraw.camera": 1,
				"com.tldraw.document": 2,
				"com.tldraw.instance": 25,
				"com.tldraw.instance_page_state": 5,
				"com.tldraw.page": 1,
				"com.tldraw.instance_presence": 6,
				"com.tldraw.pointer": 1,
				"com.tldraw.shape": 4,
				"com.tldraw.asset.bookmark": 2,
				"com.tldraw.asset.image": 5,
				"com.tldraw.asset.video": 5,
				"com.tldraw.shape.group": 0,
				"com.tldraw.shape.text": 3,
				"com.tldraw.shape.bookmark": 2,
				"com.tldraw.shape.draw": 2,
				"com.tldraw.shape.geo": 10,
				"com.tldraw.shape.note": 9,
				"com.tldraw.shape.line": 5,
				"com.tldraw.shape.frame": 1,
				"com.tldraw.shape.arrow": 6,
				"com.tldraw.shape.highlight": 1,
				"com.tldraw.shape.embed": 4,
				"com.tldraw.shape.image": 5,
				"com.tldraw.shape.video": 4,
				"com.tldraw.shape.discourse-node": 0,
				"com.tldraw.shape.discourse-relation": 0,
				"com.tldraw.binding.arrow": 1,
				"com.tldraw.binding.discourse-relation": 0,
				"com.discourse-graph.obsidian.discourse-node": 1
			}
		},
		"records": [
			{
				"x": 0,
				"y": 0,
				"lastActivityTimestamp": 0,
				"meta": {},
				"id": "pointer:pointer",
				"typeName": "pointer"
			},
			{
				"x": 10,
				"y": 20,
				"rotation": 0,
				"isLocked": false,
				"opacity": 1,
				"meta": {},
				"id": "shape:arrow1",
				"type": "arrow",
				"props": {
					"kind": "arc",
					"elbowMidPoint": 0.5,
					"dash": "draw",
					"size": "m",
					"fill": "none",
					"color": "red",
					"labelColor": "black",
					"bend": 0,
					"start": {
						"x": 0,
						"y": 0
					},
					"end": {
						"x": 2,
						"y": 0
					},
					"arrowheadStart": "none",
					"arrowheadEnd": "arrow",
					"text": "",
					"labelPosition": 0.5,
					"font": "draw",
					"scale": 1
				},
				"parentId": "page:page",
				"index": "a2V",
				"typeName": "shape"
			},
			{
				"x": 10,
				"y": 20,
				"rotation": 0,
				"isLocked": false,
				"opacity": 1,
				"meta": {},
				"id": "shape:arrow2",
				"type": "arrow",
				"props": {
					"kind": "arc",
					"elbowMidPoint": 0.5,
					"dash": "draw",
					"size": "m",
					"fill": "none",
					"color": "red",
					"labelColor": "black",
					"bend": 0,
					"start": {
						"x": 0,
						"y": 0
					},
					"end": {
						"x": 2,
						"y": 0
					},
					"arrowheadStart": "none",
					"arrowheadEnd": "arrow",
					"text": "",
					"labelPosition": 0.5,
					"font": "draw",
					"scale": 1
				},
				"parentId": "page:page",
				"index": "a3V",
				"typeName": "shape"
			},
			{
				"meta": {},
				"id": "binding:-0f7_OABWZOVmwTimPduY",
				"fromId": "shape:arrow1",
				"toId": "shape:claim",
				"type": "arrow",
				"props": {
					"isPrecise": true,
					"isExact": false,
					"normalizedAnchor": {
						"x": 0.25,
						"y": 0.5
					},
					"snap": "none",
					"terminal": "start"
				},
				"typeName": "binding"
			},
			{
				"x": 0,
				"y": 0,
				"rotation": 0,
				"isLocked": false,
				"opacity": 1,
				"meta": {},
				"id": "shape:claim",
				"typeName": "shape",
				"type": "discourse-node",
				"index": "a1",
				"parentId": "page:page",
				"props": {
					"w": 300,
					"h": 100,
					"src": "asset:obsidian.blockref.3b3b0174-1fbc-46f9-9bac-433aff4d517e",
					"title": "CLM - Swallows can carry coconuts",
					"nodeTypeId": "node_Hq8-mPz4RtUe1WsXoK6Jv",
					"size": "m",
					"fontFamily": "sans"
				}
			},
			{
				"x": 10,
				"y": 20,
				"rotation": 0,
				"isLocked": false,
				"opacity": 1,
				"meta": {},
				"id": "shape:arrow3",
				"type": "arrow",
				"props": {
					"kind": "arc",
					"elbowMidPoint": 0.5,
					"dash": "draw",
					"size": "m",
					"fill": "none",
					"color": "red",
					"labelColor": "black",
					"bend": 0,
					"start": {
						"x": 0,
						"y": 0
					},
					"end": {
						"x": 2,
						"y": 0
					},
					"arrowheadStart": "none",
					"arrowheadEnd": "arrow",
					"text": "",
					"labelPosition": 0.5,
					"font": "draw",
					"scale": 1
				},
				"parentId": "page:page",
				"index": "a5",
				"typeName": "shape"
			},
			{
				"meta": {},
				"id": "binding:JweZe-92K54pDJmvdjAnC",
				"fromId": "shape:arrow5",
				"toId": "shape:claim",
				"type": "arrow",
				"props": {
					"isPrecise": false,
					"isExact": false,
					"normalizedAnchor": {
						"x": 0.5,
						"y": 0.5
					},
					"snap": "none",
					"terminal": "end"
				},
				"typeName": "binding"
			},
			{
				"meta": {},
				"id": "binding:ZN2aVvNIJd4HMCH13DesB",
				"fromId": "shape:arrow5",
				"toId": "shape:evidence",
				"type": "arrow",
				"props": {
					"isPrecise": true,
					"isExact": false,
					"normalizedAnchor": {
						"x": 0.25,
						"y": 0.5
					},
					"snap": "none",
					"terminal": "start"
				},
				"typeName": "binding"
			},
			{
				"x": 10,
				"y": -880,
				"rotation": 0,
				"isLocked": false,
				"opacity": 1,
				"meta": {},
				"id": "shape:arrow4",
				"type": "arrow",
				"props": {
					"kind": "arc",
					"elbowMidPoint": 0.5,
					"dash": "draw",
					"size": "m",
					"fill": "none",
					"color": "red",
					"labelColor": "black",
					"bend": 0,
					"start": {
						"x": 0,
						"y": 0
					},
					"end": {
						"x": 2,
						"y": 0
					},
					"arrowheadStart": "none",
					"arrowheadEnd": "arrow",
					"text": "",
					"labelPosition": 0.5,
					"font": "draw",
					"scale": 1
				},
				"parentId": "shape:group",
				"index": "a3",
				"typeName": "shape"
			},
			{
				"meta": {},
				"id": "binding:NLxLvBtEDWYyWZjmkAyON",
				"fromId": "shape:arrow3",
				"toId": "shape:evidence",
				"type": "arrow",
				"props": {
					"isPrecise": false,
					"isExact": false,
					"normalizedAnchor": {
						"x": 0.5,
						"y": 0.5
					},
					"snap": "none",
					"terminal": "end"
				},
				"typeName": "binding"
			},
			{
				"x": 0,
				"y": 0,
				"z": 1,
				"meta": {},
				"id": "camera:page:page",
				"typeName": "camera"
			},
			{
				"x": 10,
				"y": 20,
				"rotation": 0,
				"isLocked": false,
				"opacity": 1,
				"meta": {},
				"id": "shape:arrow5",
				"type": "arrow",
				"props": {
					"kind": "arc",
					"elbowMidPoint": 0.5,
					"dash": "draw",
					"size": "m",
					"fill": "none",
					"color": "red",
					"labelColor": "black",
					"bend": 60,
					"start": {
						"x": 0,
						"y": 0
					},
					"end": {
						"x": 2,
						"y": 0
					},
					"arrowheadStart": "none",
					"arrowheadEnd": "arrow",
					"text": "",
					"labelPosition": 0.5,
					"font": "draw",
					"scale": 1
				},
				"parentId": "page:page",
				"index": "a2F",
				"typeName": "shape"
			},
			{
				"meta": {},
				"id": "binding:gMNfXORG5tKOUutTC9S_J",
				"fromId": "shape:arrow1",
				"toId": "shape:evidence",
				"type": "arrow",
				"props": {
					"isPrecise": false,
					"isExact": false,
					"normalizedAnchor": {
						"x": 0.5,
						"y": 0.5
					},
					"snap": "none",
					"terminal": "end"
				},
				"typeName": "binding"
			},
			{
				"x": 0,
				"y": 900,
				"rotation": 0,
				"isLocked": false,
				"opacity": 1,
				"meta": {},
				"id": "shape:group",
				"type": "group",
				"parentId": "page:page",
				"index": "a6",
				"props": {},
				"typeName": "shape"
			},
			{
				"x": 10,
				"y": 20,
				"rotation": 0,
				"isLocked": false,
				"opacity": 1,
				"meta": {},
				"id": "shape:arrow6",
				"type": "arrow",
				"props": {
					"kind": "arc",
					"elbowMidPoint": 0.5,
					"dash": "draw",
					"size": "l",
					"fill": "none",
					"color": "red",
					"labelColor": "black",
					"bend": 0,
					"start": {
						"x": 0,
						"y": 0
					},
					"end": {
						"x": 2,
						"y": 0
					},
					"arrowheadStart": "arrow",
					"arrowheadEnd": "arrow",
					"text": "",
					"labelPosition": 0.5,
					"font": "draw",
					"scale": 1
				},
				"parentId": "page:page",
				"index": "a3F",
				"typeName": "shape"
			},
			{
				"meta": {},
				"id": "binding:kVAu7Ro-Hoy8V4Ab5Zw2x",
				"fromId": "shape:arrow2",
				"toId": "shape:claim",
				"type": "arrow",
				"props": {
					"isPrecise": true,
					"isExact": false,
					"normalizedAnchor": {
						"x": 0.25,
						"y": 0.5
					},
					"snap": "none",
					"terminal": "start"
				},
				"typeName": "binding"
			},
			{
				"x": 100,
				"y": 500,
				"rotation": 0,
				"isLocked": false,
				"opacity": 1,
				"meta": {},
				"id": "shape:note",
				"type": "note",
				"props": {
					"color": "black",
					"richText": {
						"type": "doc",
						"content": [
							{
								"type": "paragraph",
								"content": [
									{
										"type": "text",
										"text": "A note"
									}
								]
							},
							{
								"type": "paragraph",
								"content": [
									{
										"type": "text",
										"text": "in two lines"
									}
								]
							}
						]
					},
					"size": "m",
					"font": "draw",
					"align": "middle",
					"verticalAlign": "middle",
					"labelColor": "black",
					"growY": 0,
					"fontSizeAdjustment": 14,
					"url": "",
					"scale": 1
				},
				"parentId": "page:page",
				"index": "a3",
				"typeName": "shape"
			},
			{
				"editingShapeId": null,
				"croppingShapeId": null,
				"selectedShapeIds": [],
				"hoveredShapeId": null,
				"erasingShapeIds": [],
				"hintingShapeIds": [],
				"focusedGroupId": null,
				"meta": {},
				"id": "instance_page_state:page:page",
				"pageId": "page:page",
				"typeName": "instance_page_state"
			},
			{
				"meta": {},
				"id": "binding:RxX4P7KO5EbLu4dqgyFYz",
				"fromId": "shape:arrow4",
				"toId": "shape:geo3",
				"type": "arrow",
				"props": {
					"isPrecise": false,
					"isExact": false,
					"normalizedAnchor": {
						"x": 0.5,
						"y": 0.5
					},
					"snap": "none",
					"terminal": "end"
				},
				"typeName": "binding"
			},
			{
				"meta": {},
				"id": "binding:3Bws0bDqHCDQyfUCjfj1R",
				"fromId": "shape:arrow3",
				"toId": "shape:geo",
				"type": "arrow",
				"props": {
					"isPrecise": true,
					"isExact": false,
					"normalizedAnchor": {
						"x": 0.25,
						"y": 0.5
					},
					"snap": "none",
					"terminal": "start"
				},
				"typeName": "binding"
			},
			{
				"x": 600,
				"y": 200,
				"rotation": 0,
				"isLocked": false,
				"opacity": 1,
				"meta": {},
				"id": "shape:evidence",
				"typeName": "shape",
				"type": "discourse-node",
				"index": "a2",
				"parentId": "page:page",
				"props": {
					"w": 300,
					"h": 100,
					"src": "asset:obsidian.blockref.2c187672-6ac3-4dd0-a644-cf40505cb15f",
					"title": "EVD - A five ounce bird cannot carry a one pound coconut",
					"nodeTypeId": "node_Zc5Lw_0yBnG7dTfAqE2Ri",
					"size": "m",
					"fontFamily": "sans"
				}
			},
			{
				"meta": {},
				"id": "binding:yp05MYYGDFtM_Aa_LnXiL",
				"fromId": "shape:arrow2",
				"toId": "shape:note",
				"type": "arrow",
				"props": {
					"isPrecise": false,
					"isExact": false,
					"normalizedAnchor": {
						"x": 0.5,
						"y": 0.5
					},
					"snap": "none",
					"terminal": "end"
				},
				"typeName": "binding"
			},
			{
				"x": 500,
				"y": 900,
				"rotation": 0,
				"isLocked": false,
				"opacity": 1,
				"meta": {},
				"id": "shape:empty",
				"type": "geo",
				"props": {
					"w": 100,
					"h": 100,
					"geo": "rectangle",
					"dash": "draw",
					"growY": 0,
					"url": "",
					"scale": 1,
					"color": "black",
					"labelColor": "black",
					"fill": "none",
					"size": "m",
					"font": "draw",
					"align": "middle",
					"verticalAlign": "middle",
					"richText": {
						"type": "doc",
						"content": [
							{
								"type": "paragraph"
							}
						]
					}
				},
				"parentId": "page:page",
				"index": "a7",
				"typeName": "shape"
			},
			{
				"x": 1000,
				"y": 0,
				"rotation": 0.5,
				"isLocked": false,
				"opacity": 1,
				"meta": {},
				"id": "shape:frame",
				"type": "frame",
				"props": {
					"w": 400,
					"h": 400,
					"name": "Frame",
					"color": "black"
				},
				"parentId": "page:page",
				"index": "a4",
				"typeName": "shape"
			},
			{
				"meta": {},
				"id": "binding:8fT6xYnz8R_cJPYiwRyiH",
				"fromId": "shape:arrow6",
				"toId": "shape:note",
				"type": "arrow",
				"props": {
					"isPrecise": true,
					"isExact": false,
					"normalizedAnchor": {
						"x": 0.25,
						"y": 0.5
					},
					"snap": "none",
					"terminal": "start"
				},
				"typeName": "binding"
			},
			{
				"x": 50,
				"y": 60,
				"rotation": 0.25,
				"isLocked": false,
				"opacity": 1,
				"meta": {},
				"id": "shape:geo",
				"type": "geo",
				"parentId": "shape:frame",
				"props": {
					"w": 120,
					"h": 80,
					"geo": "rectangle",
					"dash": "draw",
					"growY": 0,
					"url": "",
					"scale": 1,
					"color": "black",
					"labelColor": "black",
					"fill": "none",
					"size": "m",
					"font": "draw",
					"align": "middle",
					"verticalAlign": "middle",
					"richText": {
						"type": "doc",
						"content": [
							{
								"type": "paragraph",
								"content": [
									{
										"type": "text",
										"text": "Boxed"
									}
								]
							}
						]
					}
				},
				"index": "a1",
				"typeName": "shape"
			},
			{
				"meta": {},
				"id": "binding:t2DKsNK8YhqEMY9HauDd-",
				"fromId": "shape:arrow4",
				"toId": "shape:geo2",
				"type": "arrow",
				"props": {
					"isPrecise": true,
					"isExact": false,
					"normalizedAnchor": {
						"x": 0.25,
						"y": 0.5
					},
					"snap": "none",
					"terminal": "start"
				},
				"typeName": "binding"
			},
			{
				"meta": {},
				"id": "binding:alwzRVFgW_iEzLkzj1glr",
				"fromId": "shape:arrow6",
				"toId": "shape:claim",
				"type": "arrow",
				"props": {
					"isPrecise": false,
					"isExact": false,
					"normalizedAnchor": {
						"x": 0.5,
						"y": 0.5
					},
					"snap": "none",
					"terminal": "end"
				},
				"typeName": "binding"
			},
			{
				"meta": {},
				"id": "page:page",
				"name": "Page 1",
				"index": "a1",
				"typeName": "page"
			},
			{
				"gridSize": 10,
				"name": "",
				"meta": {},
				"id": "document:document",
				"typeName": "document"
			},
			{
				"followingUserId": null,
				"opacityForNextShape": 1,
				"stylesForNextShape": {},
				"brush": null,
				"scribbles": [],
				"cursor": {
					"type": "default",
					"rotation": 0
				},
				"isFocusMode": false,
				"exportBackground": true,
				"isDebugMode": false,
				"isToolLocked": false,
				"screenBounds": {
					"x": 0,
					"y": 0,
					"w": 1080,
					"h": 720
				},
				"insets": [
					false,
					false,
					false,
					false
				],
				"zoomBrush": null,
				"isGridMode": false,
				"isPenMode": false,
				"chatMessage": "",
				"isChatting": false,
				"highlightedUserIds": [],
				"isFocused": false,
				"devicePixelRatio": 1,
				"isCoarsePointer": false,
				"isHoveringCanvas": null,
				"openMenus": [],
				"isChangingStyle": false,
				"isReadonly": false,
				"meta": {},
				"duplicateProps": null,
				"id": "instance:instance",
				"currentPageId": "page:page",
				"typeName": "instance"
			},
			{
				"x": 0,
				"y": 0,
				"rotation": 0,
				"isLocked": false,
				"opacity": 1,
				"meta": {},
				"id": "shape:geo2",
				"type": "geo",
				"props": {
					"w": 100,
					"h": 100,
					"geo": "rectangle",
					"dash": "draw",
					"growY": 0,
					"url": "",
					"scale": 1,
					"color": "black",
					"labelColor": "black",
					"fill": "none",
					"size": "m",
					"font": "draw",
					"align": "middle",
					"verticalAlign": "middle",
					"richText": {
						"type": "doc",
						"content": [
							{
								"type": "paragraph"
							}
						]
					}
				},
				"parentId": "shape:group",
				"index": "a1",
				"typeName": "shape"
			},
			{
				"x": 200,
				"y": 50,
				"rotation": 0,
				"isLocked": false,
				"opacity": 1,
				"meta": {},
				"id": "shape:geo3",
				"type": "geo",
				"props": {
					"w": 100,
					"h": 100,
					"geo": "rectangle",
					"dash": "draw",
					"growY": 0,
					"url": "",
					"scale": 1,
					"color": "black",
					"labelColor": "black",
					"fill": "none",
					"size": "m",
					"font": "draw",
					"align": "middle",
					"verticalAlign": "middle",
					"richText": {
						"type": "doc",
						"content": [
							{
								"type": "paragraph"
							}
						]
					}
				},
				"parentId": "shape:group",
				"index": "a2",
				"typeName": "shape"
			}
		]
	}
}
!!!_END_OF_TLDRAW_DG_DATA__DO_NOT_CHANGE_THIS_PHRASE_!!!
```
[[CLM - Swallows can carry coconuts]]
^3b3b0174-1fbc-46f9-9bac-433aff4d517e

[[EVD - A five ounce bird cannot carry a one pound coconut]]
^2c187672-6ac3-4dd0-a644-cf40505cb15f
