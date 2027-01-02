# Changelog

## [0.4.0](https://github.com/fino-run/taro/compare/v0.3.0...v0.4.0) (2027-01-02)


### ⚠ BREAKING CHANGES

* **cli:** refuse a build whose output directory is its input directory ([#350](https://github.com/fino-run/taro/issues/350))
* **compiler:** accept arrays and maps in types as Luau writes them ([#295](https://github.com/fino-run/taro/issues/295))

### Features

* **cli:** print the one-page guide with taro guide ([#296](https://github.com/fino-run/taro/issues/296)) ([9048345](https://github.com/fino-run/taro/commit/90483450f0e757c6c8740845e7b1ec55487d6d6a))
* **cli:** read every page of a list from an API ([#266](https://github.com/fino-run/taro/issues/266)) ([d517d36](https://github.com/fino-run/taro/commit/d517d3667995097b516f2ca9bf31d1c83bb6ba2c))
* **compiler:** accept arrays and maps in types as Luau writes them ([#295](https://github.com/fino-run/taro/issues/295)) ([a9ec24e](https://github.com/fino-run/taro/commit/a9ec24e350703fab331850ef4b7a34cd7bf42cb3))
* **compiler:** report every error of a file at once ([#291](https://github.com/fino-run/taro/issues/291)) ([ec37fb0](https://github.com/fino-run/taro/commit/ec37fb08702fba6919e6e76555f9b668d34e1e62))
* **vscode:** show what taro check finds while typing ([#267](https://github.com/fino-run/taro/issues/267)) ([fe9a5c6](https://github.com/fino-run/taro/commit/fe9a5c693fcebcfa71ade552d9dd07f7954f79ca))


### Bug Fixes

* **cli:** keep a program running while work is pending ([#329](https://github.com/fino-run/taro/issues/329)) ([86112c4](https://github.com/fino-run/taro/commit/86112c4ae341ff87b5ef06d5853bf7d4f0251772))
* **cli:** keep build off its source and list what check skipped ([#334](https://github.com/fino-run/taro/issues/334)) ([303169f](https://github.com/fino-run/taro/commit/303169fdf05ec1435516085a5676025675ab26c6))
* **cli:** name a module that build and check cannot find ([#331](https://github.com/fino-run/taro/issues/331)) ([0911858](https://github.com/fino-run/taro/commit/091185830974b801f2d3ae26910ed03bf2f253d1))
* **cli:** name the .taro line of an error in a file with a long path ([#354](https://github.com/fino-run/taro/issues/354)) ([b55d9a0](https://github.com/fino-run/taro/commit/b55d9a0f4803173699baa735d12a0cab322628e5))
* **cli:** read CRLF and byte order marks in add api, add mcp and .luaurc ([#349](https://github.com/fino-run/taro/issues/349)) ([684de91](https://github.com/fino-run/taro/commit/684de916b6fe0ee8741e844d6f0952b418e4bb64))
* **cli:** refuse a build whose output directory is its input directory ([#350](https://github.com/fino-run/taro/issues/350)) ([bd823ce](https://github.com/fino-run/taro/commit/bd823ce95af530ed6fb1bcbeb77554739d8ed1b0))
* **compiler:** accept a function with several results that ends in error ([#337](https://github.com/fino-run/taro/issues/337)) ([f0aac77](https://github.com/fino-run/taro/commit/f0aac775099e9fb38a238d485cceed42bdb62b6c))
* **compiler:** accept process.exit at the end of a branch in check ([#282](https://github.com/fino-run/taro/issues/282)) ([3aca28d](https://github.com/fino-run/taro/commit/3aca28d3d4859c2f9b7b2d2eeabdc6d597270c1f))
* **compiler:** give nil for an unmatched case where the declared results allow it ([#317](https://github.com/fino-run/taro/issues/317)) ([9b9d2b6](https://github.com/fino-run/taro/commit/9b9d2b62993b7c4115b19b9b9f47022f876b64e6))
* **compiler:** leave out the clauses of a case that cannot run ([#283](https://github.com/fino-run/taro/issues/283)) ([945c2c9](https://github.com/fino-run/taro/commit/945c2c94e5fbce70d847582b7cdffe521f50c933)), closes [#281](https://github.com/fino-run/taro/issues/281)
* **compiler:** let a local have the name of a temporary ([#286](https://github.com/fino-run/taro/issues/286)) ([1e55517](https://github.com/fino-run/taro/commit/1e5551746c2c9fdcd08ca5bde6d2a63526e84479)), closes [#285](https://github.com/fino-run/taro/issues/285)
* **compiler:** return every value of values in a branch of if or when ([#303](https://github.com/fino-run/taro/issues/303)) ([e18b173](https://github.com/fino-run/taro/commit/e18b173248cd2cde19943715b159e88eb07af6b7))
* **compiler:** type a case that ends with a name without nil ([#280](https://github.com/fino-run/taro/issues/280)) ([90fc924](https://github.com/fino-run/taro/commit/90fc924e66d40c82c4e39ed05209832e1b667105)), closes [#279](https://github.com/fino-run/taro/issues/279)
* **compiler:** type a case that handles every tag without nil ([#288](https://github.com/fino-run/taro/issues/288)) ([6413cd8](https://github.com/fino-run/taro/commit/6413cd8421433eccfb796e1f7e7323202b4076ea)), closes [#284](https://github.com/fino-run/taro/issues/284)
* **compiler:** write the declared number of results where the compiler adds them ([#321](https://github.com/fino-run/taro/issues/321)) ([67b741f](https://github.com/fino-run/taro/commit/67b741f9f1c2c7ed61643f01ca49b25b655cb167))
* **lib:** let a program exit after an MCP timeout ([#339](https://github.com/fino-run/taro/issues/339)) ([b3363e2](https://github.com/fino-run/taro/commit/b3363e2114836ab4e029ebc6a717c1eeb82212ad))
* **lib:** merge the tables after a nil argument ([#304](https://github.com/fino-run/taro/issues/304)) ([7255403](https://github.com/fino-run/taro/commit/7255403bc8d9f9f2a82c6339d8a8e4c00b1aeed8))
* **lib:** send the values of number keys in the query and form of an API request ([#352](https://github.com/fino-run/taro/issues/352)) ([d9dd8b7](https://github.com/fino-run/taro/commit/d9dd8b70623d3ce62147a9cbf085cd7d2edc40ab))
* **lib:** show every entry of a table with a gap in view ([#305](https://github.com/fino-run/taro/issues/305)) ([d75f9c7](https://github.com/fino-run/taro/commit/d75f9c7fc68b5bc1328310bfb2b043dfcb8a5dd8))
* **reader:** skip a byte order mark at the start of a file ([#313](https://github.com/fino-run/taro/issues/313)) ([8635f7f](https://github.com/fino-run/taro/commit/8635f7faccd7023b1e720e9d6657c7cec4cd820c))
* **test:** report a case without a match in test --auto ([#336](https://github.com/fino-run/taro/issues/336)) ([3a70cf0](https://github.com/fino-run/taro/commit/3a70cf0b1be3b927bbb0f8474b63330b85ef0115))
* **test:** report a test that waits in a yield that nothing resumes ([#347](https://github.com/fino-run/taro/issues/347)) ([d1d6609](https://github.com/fino-run/taro/commit/d1d660909c8509ae1777e9734d17111029ceebe9))

## [0.3.0](https://github.com/fino-run/taro/compare/v0.2.0...v0.3.0) (2027-01-01)


### ⚠ BREAKING CHANGES

* **reader:** a name followed directly by `[` and `#` followed directly by a name are errors. Put a space before the `[`, as in `(fn f [x] x)` for `(fn f[x] x)`, and write `(fn [] name)` for `#name`.
* **lib:** keep a record's type through merge, assoc and paths ([#225](https://github.com/fino-run/taro/issues/225))
* **compiler:** splice, for macros that give several top-level forms ([#219](https://github.com/fino-run/taro/issues/219))
* **compiler:** type-fn, for functions that compute a type ([#223](https://github.com/fino-run/taro/issues/223))

### Features

* **cli:** depend on a library through a .luaurc alias ([#167](https://github.com/fino-run/taro/issues/167)) ([1854ebb](https://github.com/fino-run/taro/commit/1854ebbddfd41d9b7a9dbee064a65251ef0732d2)), closes [#111](https://github.com/fino-run/taro/issues/111)
* **cli:** report a loop over indexes and a parameter named as a type ([#252](https://github.com/fino-run/taro/issues/252)) ([b30ab40](https://github.com/fino-run/taro/commit/b30ab4017b40161ff793a3ed401c569bd84f6fe9))
* **cli:** report case tags that the type does not have, and missing ones ([#221](https://github.com/fino-run/taro/issues/221)) ([b0fd6e7](https://github.com/fino-run/taro/commit/b0fd6e7e2544b0a5a700b0b9fb60fa348e2cdfac)), closes [#197](https://github.com/fino-run/taro/issues/197)
* **cli:** send files to the endpoints of an API ([#265](https://github.com/fino-run/taro/issues/265)) ([d879562](https://github.com/fino-run/taro/commit/d87956245614710d216a143276750169044f293f))
* **cli:** taro new creates a project ([#173](https://github.com/fino-run/taro/issues/173)) ([a514352](https://github.com/fino-run/taro/commit/a5143527e7b27864581e578c914ada0516f219bc)), closes [#103](https://github.com/fino-run/taro/issues/103)
* **cli:** write a typed module from an MCP server ([#260](https://github.com/fino-run/taro/issues/260)) ([476a4bb](https://github.com/fino-run/taro/commit/476a4bb153925a954f1c98220ecbd981a1e26c48))
* **cli:** write a typed module from an MCP server over HTTP ([#264](https://github.com/fino-run/taro/issues/264)) ([7ec9e72](https://github.com/fino-run/taro/commit/7ec9e727bff9f5d5470dd4237766becb7775502f))
* **cli:** write typed modules from an OpenAPI description ([#261](https://github.com/fino-run/taro/issues/261)) ([ad12f38](https://github.com/fino-run/taro/commit/ad12f38e30be02c16a3ad44f841577a7a47539e0))
* **compiler:** hint at @taro/core for the names it has, and at if for return ([#250](https://github.com/fino-run/taro/issues/250)) ([25b0772](https://github.com/fino-run/taro/commit/25b0772ae59e68b3f099c04c832255617fff6b3b)), closes [#206](https://github.com/fino-run/taro/issues/206)
* **compiler:** splice, for macros that give several top-level forms ([#219](https://github.com/fino-run/taro/issues/219)) ([5c942a2](https://github.com/fino-run/taro/commit/5c942a2b840431eb045232575311a2cd8e3bf473)), closes [#196](https://github.com/fino-run/taro/issues/196)
* **compiler:** type function literals from the call they are in ([#195](https://github.com/fino-run/taro/issues/195)) ([c614d4d](https://github.com/fino-run/taro/commit/c614d4db68c6425d8253db845dd6d1900094e694)), closes [#194](https://github.com/fino-run/taro/issues/194)
* **compiler:** type-fn, for functions that compute a type ([#223](https://github.com/fino-run/taro/issues/223)) ([8b606c5](https://github.com/fino-run/taro/commit/8b606c52cd2f0d987632a5bd60fb86a2738add48)), closes [#222](https://github.com/fino-run/taro/issues/222)
* **fmt:** indent bodies of def* and with-* macros ([#161](https://github.com/fino-run/taro/issues/161)) ([1315cf9](https://github.com/fino-run/taro/commit/1315cf91f73c03ed3b64ade596ca84490dae2271)), closes [#109](https://github.com/fino-run/taro/issues/109)
* **lib:** 40 more functions in @taro/core ([#234](https://github.com/fino-run/taro/issues/234)) ([f07ff1d](https://github.com/fino-run/taro/commit/f07ff1d70eab88675929f786f31734f3fe228d79)), closes [#233](https://github.com/fino-run/taro/issues/233)
* **lib:** add script-args, the same run and built ([#164](https://github.com/fino-run/taro/issues/164)) ([85b16d7](https://github.com/fino-run/taro/commit/85b16d753f86e2d11208d7d2911f1022693a929b)), closes [#125](https://github.com/fino-run/taro/issues/125)
* **lib:** decode, JSON Schema and random values from a schema ([#231](https://github.com/fino-run/taro/issues/231)) ([1b49586](https://github.com/fino-run/taro/commit/1b49586e1785e21aeeb7c37a59b1b058780311bc)), closes [#228](https://github.com/fino-run/taro/issues/228)
* **lib:** keep a record's type through merge, assoc and paths ([#225](https://github.com/fino-run/taro/issues/225)) ([1645e71](https://github.com/fino-run/taro/commit/1645e7146baa1269736511d9a86dec8e000bd1c4)), closes [#224](https://github.com/fino-run/taro/issues/224)
* **lib:** report unknown fields in a table argument ([#253](https://github.com/fino-run/taro/issues/253)) ([3069505](https://github.com/fino-run/taro/commit/30695051eca1049d0dbf4a19fa651bfe7f675a45))
* **lib:** schemas, one definition for a type and a validator ([#227](https://github.com/fino-run/taro/issues/227)) ([be78bce](https://github.com/fino-run/taro/commit/be78bce5ec0c17bc454ad2da63f8d7147e31ffa4)), closes [#226](https://github.com/fino-run/taro/issues/226)
* **macros:** types on fresh names, and checks for forms built by hand ([#172](https://github.com/fino-run/taro/issues/172)) ([ca6e8bb](https://github.com/fino-run/taro/commit/ca6e8bbca0873db4b20fc5f5f367f62fd5432a68)), closes [#169](https://github.com/fino-run/taro/issues/169) [#168](https://github.com/fino-run/taro/issues/168)
* **reader:** reject xs[1] and #xs, which meant something else ([#251](https://github.com/fino-run/taro/issues/251)) ([2b11896](https://github.com/fino-run/taro/commit/2b118961c2ebe11da904abd5f3eeb3d89eda35f4))
* **repl:** comma commands ([#159](https://github.com/fino-run/taro/issues/159)) ([d32c6c0](https://github.com/fino-run/taro/commit/d32c6c002e12ca69aa397b67dc378b20cabb5322)), closes [#93](https://github.com/fino-run/taro/issues/93)
* **repl:** JSON lines protocol for editors ([#170](https://github.com/fino-run/taro/issues/170)) ([34bbf7f](https://github.com/fino-run/taro/commit/34bbf7f0fcbeefa7ce97b1019432ce75f48f28a1))
* **test:** taro test --auto, tests made from function types ([#235](https://github.com/fino-run/taro/issues/235)) ([af25fa6](https://github.com/fino-run/taro/commit/af25fa6d89b38e6ef30b17bc178b07171a4ad307)), closes [#211](https://github.com/fino-run/taro/issues/211)
* **types:** record fields whose names are not keywords ([#230](https://github.com/fino-run/taro/issues/230)) ([af953af](https://github.com/fino-run/taro/commit/af953afcfd663370cff72f5c2f2ca8546c3e8462)), closes [#229](https://github.com/fino-run/taro/issues/229)
* **types:** type parameters that stand for several values ([#259](https://github.com/fino-run/taro/issues/259)) ([dd8c15e](https://github.com/fino-run/taro/commit/dd8c15ea3acce284a22b8dc4db9df33ccdfc3c56)), closes [#258](https://github.com/fino-run/taro/issues/258)
* **vscode:** evaluate code in a REPL session ([#174](https://github.com/fino-run/taro/issues/174)) ([99db898](https://github.com/fino-run/taro/commit/99db89843c893f10a865f7cbaa453b1cfec8fa61)), closes [#94](https://github.com/fino-run/taro/issues/94)


### Bug Fixes

* **cli:** accept a narrowed any in calls of type functions ([#263](https://github.com/fino-run/taro/issues/263)) ([31331a5](https://github.com/fino-run/taro/commit/31331a5bce1e8f8e4ecf7d977c7213250b6ab7a2)), closes [#262](https://github.com/fino-run/taro/issues/262)
* **cli:** check fails when luau-analyze does not finish ([#179](https://github.com/fino-run/taro/issues/179)) ([6c5ef29](https://github.com/fino-run/taro/commit/6c5ef2968f8707c77ffa789e0d10b0a59b46ba3b)), closes [#176](https://github.com/fino-run/taro/issues/176)
* **cli:** check reads files whose names start with a dash ([#198](https://github.com/fino-run/taro/issues/198)) ([fce6a31](https://github.com/fino-run/taro/commit/fce6a318a75e106cbf31da910f757ff07bbec653)), closes [#180](https://github.com/fino-run/taro/issues/180)
* **cli:** report Luau's limits at their Taro position, in check too ([#246](https://github.com/fino-run/taro/issues/246)) ([9ff2f59](https://github.com/fino-run/taro/commit/9ff2f5900b5aeba845b3a7b4bdccc10999ee3e37)), closes [#204](https://github.com/fino-run/taro/issues/204)
* **compiler:** a literal's parameter that nothing types is any ([#237](https://github.com/fino-run/taro/issues/237)) ([5d1f1b0](https://github.com/fino-run/taro/commit/5d1f1b09ffb8bb488b941f2ffed7559b30ed655b)), closes [#236](https://github.com/fino-run/taro/issues/236)
* **compiler:** a type before a typed rest pattern, and two bad errors ([#175](https://github.com/fino-run/taro/issues/175)) ([7bfeb45](https://github.com/fino-run/taro/commit/7bfeb45b953a05665681d04350ddd45c9915f81f))
* **compiler:** check accepts code that ends by printing in branches ([#239](https://github.com/fino-run/taro/issues/239)) ([488a928](https://github.com/fino-run/taro/commit/488a928570b8ef6ed00473154ba13e466afbd432)), closes [#232](https://github.com/fino-run/taro/issues/232)
* **compiler:** keep a local named error or math from capturing generated code ([#245](https://github.com/fino-run/taro/issues/245)) ([2d01121](https://github.com/fino-run/taro/commit/2d0112164cadf0c57e89fff6b54af7a181cada35)), closes [#201](https://github.com/fino-run/taro/issues/201)
* **compiler:** pick-values keeps its count as a last argument ([#171](https://github.com/fino-run/taro/issues/171)) ([84e4213](https://github.com/fino-run/taro/commit/84e42131a3cc34167ab74743990d9ed9226ec273)), closes [#165](https://github.com/fino-run/taro/issues/165) [#160](https://github.com/fino-run/taro/issues/160)
* **compiler:** read every path of a case pattern before binding its names ([#243](https://github.com/fino-run/taro/issues/243)) ([230ea9e](https://github.com/fino-run/taro/commit/230ea9ea5f5c7e1a126b900eb16e447fe8a35c3b)), closes [#200](https://github.com/fino-run/taro/issues/200)
* **compiler:** type a case with a catch-all without nil ([#244](https://github.com/fino-run/taro/issues/244)) ([01f3b97](https://github.com/fino-run/taro/commit/01f3b9745749594fbef19c42209c861a06cdb473)), closes [#202](https://github.com/fino-run/taro/issues/202)
* **lib:** compare the names of fields in assoc and merge ([#257](https://github.com/fino-run/taro/issues/257)) ([b68451c](https://github.com/fino-run/taro/commit/b68451ce257c102cb47628b21e60f02740892238)), closes [#256](https://github.com/fino-run/taro/issues/256)
* **lib:** handle NaN and nil keys in core functions ([#183](https://github.com/fino-run/taro/issues/183)) ([336e566](https://github.com/fino-run/taro/commit/336e566f64700d9dc88a129245bc75a14881cd48)), closes [#182](https://github.com/fino-run/taro/issues/182)
* **lib:** lines keeps a final \r that no \n follows ([#187](https://github.com/fino-run/taro/issues/187)) ([09d0e62](https://github.com/fino-run/taro/commit/09d0e620b3ef46d4e0a45a490c8f4fafb954ba22)), closes [#186](https://github.com/fino-run/taro/issues/186)
* **lib:** parse-args reads -12 as a plain argument ([#191](https://github.com/fino-run/taro/issues/191)) ([6b4b2c3](https://github.com/fino-run/taro/commit/6b4b2c31987abde7942aeef3ee544465912b55d1)), closes [#190](https://github.com/fino-run/taro/issues/190)
* **lib:** parse-args rejects a number option without a value ([#189](https://github.com/fino-run/taro/issues/189)) ([f4a2647](https://github.com/fino-run/taro/commit/f4a2647297ec9c3b9a60a69de347069a8c1fd802)), closes [#188](https://github.com/fino-run/taro/issues/188)
* **lib:** sh and sh! fail when the program is killed ([#199](https://github.com/fino-run/taro/issues/199)) ([b397a43](https://github.com/fino-run/taro/commit/b397a43844b0f2b122d2e0e1e437bb1c5e901c76)), closes [#178](https://github.com/fino-run/taro/issues/178)
* **lib:** trim takes linear time ([#185](https://github.com/fino-run/taro/issues/185)) ([f2ba6e3](https://github.com/fino-run/taro/commit/f2ba6e3fc4d2f19d2a2596c348d5ed5bbcc34315)), closes [#184](https://github.com/fino-run/taro/issues/184)
* **macros:** unquote forms built by hand, and document source as forms ([#163](https://github.com/fino-run/taro/issues/163)) ([e1a4875](https://github.com/fino-run/taro/commit/e1a48755a533f439cb810a52924cba485905fa17))


### Performance

* **cli:** run Taro code with fast built-in calls and native code ([#181](https://github.com/fino-run/taro/issues/181)) ([7c1590e](https://github.com/fino-run/taro/commit/7c1590e35961e619c776dde75aaea72f3a22e55a)), closes [#177](https://github.com/fino-run/taro/issues/177)
* **compiler:** build the rest of an array once in a case pattern ([#247](https://github.com/fino-run/taro/issues/247)) ([08396ad](https://github.com/fino-run/taro/commit/08396ad46de71dad988a69da3c74f6d00f0edd76)), closes [#203](https://github.com/fino-run/taro/issues/203)

## [0.2.0](https://github.com/fino-run/taro/compare/v0.1.0...v0.2.0) (2026-12-30)


### ⚠ BREAKING CHANGES

* **compiler:** spread a call's values in the last argument or array item ([#131](https://github.com/fino-run/taro/issues/131))
* **cli:** run files by default, -c to compile, REPL with no arguments ([#115](https://github.com/fino-run/taro/issues/115))

### Features

* **cli:** -i and -o, and parse-args for scripts ([#117](https://github.com/fino-run/taro/issues/117)) ([88a24b9](https://github.com/fino-run/taro/commit/88a24b9289ad82ebc5404a34a026c639e83f3d22))
* **cli:** [@taro](https://github.com/taro) libraries and taro test ([#113](https://github.com/fino-run/taro/issues/113)) ([66e0344](https://github.com/fino-run/taro/commit/66e0344070dd04fbfc6836851172a2b9dabf527f))
* **cli:** Lune's libraries without a require, and sh in @taro/script ([#116](https://github.com/fino-run/taro/issues/116)) ([7744566](https://github.com/fino-run/taro/commit/774456606f84b2dd7ae086646f12b1b9351f7af0))
* **cli:** run files by default, -c to compile, REPL with no arguments ([#115](https://github.com/fino-run/taro/issues/115)) ([5b660f9](https://github.com/fino-run/taro/commit/5b660f94e42ff8577ad2ea7db702dea9f12c2fd8))
* **cli:** scripting basics: shebang, taro -e, check with Lune types ([#99](https://github.com/fino-run/taro/issues/99)) ([5bf758b](https://github.com/fino-run/taro/commit/5bf758b0590ec127b5662428e2dd3be9ba85187d))
* **cli:** several paths for fmt and check ([#119](https://github.com/fino-run/taro/issues/119)) ([908dd5c](https://github.com/fino-run/taro/commit/908dd5cdeaecbbd3a13f30cf70712982528db39b))
* **cli:** taro task names each task and sh! command on stderr ([#140](https://github.com/fino-run/taro/issues/140)) ([ff71ad7](https://github.com/fino-run/taro/commit/ff71ad7124e0638c41f840735d6b556cd3b79de7))
* **cli:** task runner (tasks.taro, taro task, taro tasks) ([#118](https://github.com/fino-run/taro/issues/118)) ([72684df](https://github.com/fino-run/taro/commit/72684df9d3046f5f2ef60e5380e7b6e2440ab51e))
* **compiler:** accept non-identifier field names in (fn t.name ...) ([#146](https://github.com/fino-run/taro/issues/146)) ([c7ce75c](https://github.com/fino-run/taro/commit/c7ce75cc1454c3c3e8017860f9435b1e5a1a685a))
* **compiler:** declare a typed var with no value ([#151](https://github.com/fino-run/taro/issues/151)) ([21b45b7](https://github.com/fino-run/taro/commit/21b45b7a1e9f4cb0304bb4e3d63796f2ea1e02c3))
* **compiler:** report an unbound name at compile time ([#138](https://github.com/fino-run/taro/issues/138)) ([4c99906](https://github.com/fino-run/taro/commit/4c99906d96269c0ed0d3da5ad8b868bca0ec3272))
* **compiler:** spread a call's values in the last argument or array item ([#131](https://github.com/fino-run/taro/issues/131)) ([39e859a](https://github.com/fino-run/taro/commit/39e859a8572c4a259f477a9037962c30db6dedcc))
* **lib:** core library, required as @taro/core ([#114](https://github.com/fino-run/taro/issues/114)) ([561dae6](https://github.com/fino-run/taro/commit/561dae6d4ff01ada78831c1d7cb8cb2c74e1bb0c))
* **types:** suggest Taro syntax when a type uses Luau spelling ([#130](https://github.com/fino-run/taro/issues/130)) ([87d7dd0](https://github.com/fino-run/taro/commit/87d7dd0a1594da55783e22a498312022479988b6))


### Bug Fixes

* **cli:** errors caught by pcall and xpcall name .taro lines ([#134](https://github.com/fino-run/taro/issues/134)) ([219b943](https://github.com/fino-run/taro/commit/219b9438b0a3e271bdb65e24a3ba3378017c5f3a))
* **cli:** map check diagnostics for required modules, and report each once ([#133](https://github.com/fino-run/taro/issues/133)) ([5bf61f9](https://github.com/fino-run/taro/commit/5bf61f953fa8514e2b3e9852c002b6b657f64702))
* **cli:** report missing luau-analyze without a stack trace ([#155](https://github.com/fino-run/taro/issues/155)) ([cc8d1e8](https://github.com/fino-run/taro/commit/cc8d1e89a5c87b985a881035967517025a6fa734))
* **cli:** runtime errors in a @taro/ library name the .taro line ([#157](https://github.com/fino-run/taro/issues/157)) ([bd94e97](https://github.com/fino-run/taro/commit/bd94e97e2642f2500fae6d53f83a3a67c17fc288)), closes [#149](https://github.com/fino-run/taro/issues/149)
* **compiler:** nest a case clause's presence tests under its tag test ([#132](https://github.com/fino-run/taro/issues/132)) ([e81a57c](https://github.com/fino-run/taro/commit/e81a57caa375d5e57cdb83f834d8f1ee3100b19a))
* **lib:** assert-match sees every value of a call ([#153](https://github.com/fino-run/taro/issues/153)) ([bf5863f](https://github.com/fino-run/taro/commit/bf5863fc8ef136d84ae4e5f537df248c8d7f0b7d))
* **macros:** give a form built by hand the macro call's position ([#147](https://github.com/fino-run/taro/issues/147)) ([ce631ca](https://github.com/fino-run/taro/commit/ce631ca2202b9f7f084ab416d007c8b259bfaeff))
* **types:** report a ? after a closing bracket and show (| T nil) ([#143](https://github.com/fino-run/taro/issues/143)) ([c8a1ea7](https://github.com/fino-run/taro/commit/c8a1ea7b467f63f08bcaf468beba9a03eb548325))

## 0.1.0 (2026-12-09)


### Features

* publish versioned binaries with release-please ([#85](https://github.com/joshrotenberg/taro/issues/85)) ([f5903bd](https://github.com/joshrotenberg/taro/commit/f5903bd0c21606a9eae46b173cb1534cf27e3ee6))

## 0.1.0 detailed notes

Written by hand before release-please generated this file; they cover everything up to the first release.

### Changed

- A string followed directly by a name, number or string, such as `"a"b`, is a reader error instead of two forms. ([#61](https://github.com/joshrotenberg/taro/issues/61))
- Importing the same macro module twice, directly or through another macro module, is allowed instead of failing with "already defined". Each module is compiled once per compile. A different macro with a name already defined is still an error. ([#60](https://github.com/joshrotenberg/taro/issues/60))
- In a function whose declared result type rules out `nil`, such as `-> number`, a `case` or `match` in tail position that no clause matches raises `no case matched` instead of returning `nil`. Clauses that cover a union now pass strict `luau-analyze` without a catch-all clause. ([#44](https://github.com/joshrotenberg/taro/issues/44))
- Local names with `-`, `?` and `!` compile to readable Luau names, such as `make_xs` for `make-xs`, `empty_p` for `empty?` and `go_bang` for `go!`, instead of hex-encoded names. A name keeps the encoded form when its readable name is also written in the module. ([#39](https://github.com/joshrotenberg/taro/issues/39))
- A statement form inside an expression, such as `(+ 1 (do ... x))`, compiles to statements hoisted before the enclosing statement and a temporary instead of an immediately called function. Evaluation order and `and`/`or` short-circuiting are kept. ([#9](https://github.com/joshrotenberg/taro/issues/9))
- A call in tail position now returns all of its results (`return f(x)` instead of `return (f(x))`), so functions can pass on multiple values.
- `` ` ``, `,` and `'` end a symbol and start a quoted form.
- `check` analyzes in a temporary `.taro-check` directory instead of beside the source file.
- `require` calls compile without surrounding parentheses, so `luau-analyze` sees exported types.
- `case` and `match` test shared leading patterns, such as `type(x) == "table"`, once for consecutive clauses, and bind only the pattern names a clause body uses. Strict `luau-analyze` now accepts `case` on tagged unions, and the `match` benchmark runs about 1.2x faster. ([#30](https://github.com/joshrotenberg/taro/issues/30), [#32](https://github.com/joshrotenberg/taro/issues/32))
- `(. t :k)` with a key that is a Luau identifier compiles to `t.k` instead of `t["k"]`, also as a `set` target.
- Table literals write string keys that are Luau identifiers as `name = v` instead of `["name"] = v`, so Luau builds the table from a template. ([#31](https://github.com/joshrotenberg/taro/issues/31))
- `icollect`, `collect`, `fcollect`, `accumulate`, `faccumulate`, `doto`, `tset`, `length`, `comment`, `values`, `case`, `match`, `break`, `continue`, `export-type`, `macro`, `import-macros`, `quote`, `quasiquote`, `unquote`, `unquote-splicing`, `hashfn`, `case-try`, `match-try`, `macros` and `macrodebug` are reserved forms and can no longer be used as local names.

### Fixed

- A macro template that names a macro imported only into the macro's own file expands that macro instead of compiling to a call to an unknown global. ([#41](https://github.com/joshrotenberg/taro/issues/41))

Bugs found by replaying fixes from Fennel's history against Taro:

- A statement that starts with `(`, such as `((fn [] ...))` or `(: "x" :upper)`, no longer produces invalid Luau when it is the first statement of a file or block.
- A nested pattern after `&` in `case` and `match`, such as `[a & [b c]]`, no longer produces invalid Luau.
- A local named `type` or `table` no longer breaks generated pattern tests and rest patterns.
- `_` can repeat in function parameters and `each` bindings.
- A statement form in a `case` guard yields one value, as it does elsewhere.
- `set` evaluates its targets' tables and keys before a value that hoists statements.
- `and` and `or` with hoisted operands assign the result from the tested value, so `luau-analyze` refines its type.
- A macro that puts strings, numbers or booleans into a form's items no longer crashes the compiler; other values are a compile error at the call.

### Added

- `(pick-values n expr)` gives exactly the first `n` values of `expr`, padded with `nil`, as in Fennel. ([#75](https://github.com/joshrotenberg/taro/issues/75))
- Loop bindings can be wrapped in parentheses, as in Fennel: `(each [(k v) (pairs t)] ...)`, also in `icollect`, `collect` and `accumulate`. ([#76](https://github.com/joshrotenberg/taro/issues/76))
- `macrodebug` takes Fennel's optional second argument: `(macrodebug form true)` gives the expansion as a string, and `(macrodebug form false)` prints it. `(macrodebug form)` still gives the string. ([#74](https://github.com/joshrotenberg/taro/issues/74))
- Number literals `.inf`, `-.inf` and `.nan` for infinity and NaN, as in Fennel. Macros can return these values, and `view` prints them with the same names. ([#73](https://github.com/joshrotenberg/taro/issues/73))
- Fennel's `import-macros` bindings: `(import-macros {: unless :swap! swap} :./control)` imports only the named macros, optionally renamed, `(import-macros c :./control)` makes `(c.unless ...)` expand, and one form can take several binding and path pairs. ([#72](https://github.com/joshrotenberg/taro/issues/72))
- `accumulate` and `faccumulate` take several accumulators as a list, `(accumulate [(lo hi) (values 0 0) ...] (values ...))`, and give them all in tail position and to a multiple binding. ([#71](https://github.com/joshrotenberg/taro/issues/71))
- `{: x}` in a table literal is shorthand for `{:x x}`, as in Fennel and in patterns. ([#70](https://github.com/joshrotenberg/taro/issues/70))
- Operators accept Fennel's operand counts: `(+)` is `0`, `(+ x)` is `x`, `(/ x)` is `1 / x`, `(.. "a")` is `"a"`, and `(< a b c)`, `(= a b c)` and `(not= a b c)` are chains of comparisons that evaluate each operand once. `(: obj name)` with a computed or non-identifier method name compiles to `obj[name](obj)`. ([#59](https://github.com/joshrotenberg/taro/issues/59))
- Macro conveniences: `(macros {...})` defines several macros, which can share helper functions; `(macrodebug form)` gives a macro call's expansion as a string; macro bodies can use `table?`, `sequence?`, `varg?`, `multi-sym?`, `macroexpand` and `view`. ([#41](https://github.com/joshrotenberg/taro/issues/41))
- `case-try` and `match-try`: a pipeline of pattern steps, each matched before the next runs, with `(catch ...)` clauses for the first value that fails to match. ([#40](https://github.com/joshrotenberg/taro/issues/40))
- Hash functions: `#(+ $1 1)` is `(fn [$1] (+ $1 1))`, with `$` for `$1` and `$...` for varargs. `#` alone is still the length operator. ([#38](https://github.com/joshrotenberg/taro/issues/38))
- A string before other forms in a `fn` body is a docstring. A named function keeps it as `---` comment lines above the generated function; previously it was evaluated and discarded. ([#37](https://github.com/joshrotenberg/taro/issues/37))
- `taro fmt` formats `.taro` files in place, `taro fmt --check` lists files that need it, and `taro fmt -` formats standard input. It keeps line breaks, comments and strings, and re-indents and respaces each line. ([#12](https://github.com/joshrotenberg/taro/issues/12))
- A VS Code extension in `editors/vscode` with a TextMate grammar for `.taro` files: special forms, definitions, type annotations, keyword strings, escapes and numbers. Format Document runs `taro fmt -`, with the command line set by `taro.command`. ([#12](https://github.com/joshrotenberg/taro/issues/12))
- Fennel's `tset`, `length`, `not=` and `comment`. ([#36](https://github.com/joshrotenberg/taro/issues/36))
- `(?. t k1 k2)` nil-safe lookup. Each level is tested against `nil`, so `luau-analyze` narrows it. ([#35](https://github.com/joshrotenberg/taro/issues/35))
- `->>`, `-?>`, `-?>>` and `doto`. `-?>` saves and tests each step, so `luau-analyze` narrows it to a non-nil type. ([#34](https://github.com/joshrotenberg/taro/issues/34))
- `icollect`, `collect`, `fcollect`, `accumulate` and `faccumulate`, with `&into` and `&until`. They compile to loops with no function calls. ([#33](https://github.com/joshrotenberg/taro/issues/33))
- Command line: `-o file.luau` writes the compiled module, `run file.taro args...` compiles and runs a program and its `.taro` modules in Lune, `repl` starts an interactive session, and `--version` prints the version. The compiler option `repl` keeps top-level names and macros between entries. ([#11](https://github.com/joshrotenberg/taro/issues/11))
- Standalone `taro` executables for Linux, macOS and Windows, built by `scripts/bundle.luau` and `lune build` and published by the release workflow for each `v*` tag, installable with `rokit add joshrotenberg/taro`. ([#11](https://github.com/joshrotenberg/taro/issues/11))
- `tests/docs.luau` checks the examples in `docs/reference.md`, `docs/fennel.md` and `README.md` against the compiler, and runs in CI. ([#14](https://github.com/joshrotenberg/taro/issues/14))
- Macros: `(macro name [params] body)`, quasiquote `` ` ``, unquote `,`, `,@`, quote `'`, auto-gensym `name#`, `gensym`, `sym`, `list`, `assert-compile`, and `(import-macros :./file)`. ([#5](https://github.com/joshrotenberg/taro/issues/5))
- `(or ...)` alternatives in `case` and `match` patterns, at any depth. ([#17](https://github.com/joshrotenberg/taro/issues/17))
- Modules: `lune run cli.luau build src -o out` compiles a directory tree, `check` accepts a directory and follows relative requires, `(export-type Name T)` emits `export type`, and type names can be qualified by a module local, such as `item.Item`. ([#10](https://github.com/joshrotenberg/taro/issues/10))
- Loop control: `(break)`, `(continue)` and `&until cond` in `for` and `each` binding vectors. ([#13](https://github.com/joshrotenberg/taro/issues/13))
- `lune run cli.luau check file.taro` reports `luau-analyze` diagnostics at `.taro` lines and columns. The compiler API adds `compileWithMap` and `locate`. ([#8](https://github.com/joshrotenberg/taro/issues/8))
- Number literals: hexadecimal `0xff`, binary `0b1010` and `_` digit separators. ([#6](https://github.com/joshrotenberg/taro/issues/6))
- String escapes: `\xNN`, `\ddd`, `\u{XXXX}`, `\z`, `\a`, `\b`, `\f`, `\v`, `\'` and backslash-newline. ([#7](https://github.com/joshrotenberg/taro/issues/7))
- Pattern matching with `case` and `match`: literals, `_`, non-nil and `?nilable` names, table patterns, repeated names, `(= value)` pins, `(where pattern guard ...)` and multiple-value patterns such as `(true v)`. Compiles to an `if`/`elseif` chain. ([#4](https://github.com/joshrotenberg/taro/issues/4))
- Singleton string types: `"circle"` or `:circle` in type position.
- Multiple values: `(values a b)`, multiple bindings `(local (a b) ...)` in `local`, `let` and `var`, `(set (a b) ...)`, and result type packs `-> (values number string)` with variadic `...T`. ([#3](https://github.com/joshrotenberg/taro/issues/3))
- Varargs: `...` as the last parameter, with an optional type (`...: number`), usable in calls, tables and tail position. Wrapper closures forward `...`. ([#2](https://github.com/joshrotenberg/taro/issues/2))
- Destructuring in `let`, `local`, `var`, function parameters and `each`: `[a b & rest &as all]`, `{:key name : shorthand &as whole}`, nested, with type annotations.
- `var` and `set` for mutable locals and table fields.
- `while`, numeric `for`, `each`, `when`, and multi-clause `if`.
- Method calls `(obj:method ...)` and `(: obj :method ...)`.
- Field and method definitions `(fn M.f ...)`, `(fn M:f ...)`.
- Indexer types `{[string] number}`.
- Statement-level code generation, so loops and blocks in statement position compile without closures.
- MIT license, contributing guide, CI, pinned toolchain in `rokit.toml`.

## 0.0.1 (spike)

- Reader, expression compiler, `fn`, `let`, `local`, `do`, `if`, threading `->`, Luau type annotations, generics, `@native` and `(native)`.
