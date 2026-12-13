class Assembler {
	[UInt16]$loadAddress
	[SymbolManager]$symbolManager
	[System.Collections.ArrayList]$assembly
	[string]$psSource
	[byte[]]$binary
	[string]$binaryHash
	[int]$MaxPasses = 25
	[int]$CurrentPass = 0
	[bool]$NoHostOutput
	[SemanticParser]$parser
	[Scope[]]$scopes
	[hashtable]$Macros = [ordered] @{0 = [ordered] @{ BRA = {param($addr)jmp $addr}}} # [ScopeID][Name] = [ScriptBlock]
	[InputFileStack]$FileStack
	[HashTable]$SourceLines
	[SegmentManager]$Segments
	[System.Collections.Generic.List[Diagnostic]]$Warnings = [System.Collections.Generic.List[Diagnostic]]::new()
	hidden [System.Collections.Generic.List[Diagnostic]]$passWarnings = [System.Collections.Generic.List[Diagnostic]]::new()
	# Values that don't fit where they go (see CheckRange); only those left in the last pass are errors
	hidden [System.Collections.Generic.List[Diagnostic]]$passErrors = [System.Collections.Generic.List[Diagnostic]]::new()


	Assembler() {
		$this.Init()
	}


	hidden [void]Init() {
		$this.loadAddress = 0x0000
		$this.assembly = [System.Collections.ArrayList]@()
		$this.FileStack = [InputFileStack]::new()
		$this.SourceLines = @{}
		$this.Segments = [SegmentManager]::new()
	}


	[void] BuildSourceLines() {
		foreach ($ctx in $this.FileStack.AllContexts) {
			$key = $ctx.FilePath  # already normalized full path

			if (-not $this.SourceLines.ContainsKey($key)) {
				# Store the lines only once, ignore duplicates
				$this.SourceLines[$key] = $ctx.Content `
					-replace "`r`n", "`n" `
					-replace "`r", "`n" `
					-replace ([char]0x2028), "`n" `
					-replace ([char]0x2029), "`n" `
					-split("`n")
			}
		}
	}


	[void] LoadFile([string]$filePath) {
		$this.FileStack.PushFile($filePath)
	}


	[void] LoadVirtualFile([string]$virtualName, [string]$sourceCode) {
		$this.FileStack.PushVirtualFile($virtualName, $sourceCode)
	}


	[void]AddLine([byte[]]$bytes, [string]$kind, [string]$invocationFile, [int]$invocationLine, [int]$invocationColumn) {

		# Write-Host "`$invocation.Line: $($invocationLine)"
		# Write-Host "File: $($invocationFile)"
		# Write-Host "Line: $($invocationLine)"
		# Write-Host "Source: $(($map = $this.parser.LineMap[$invocation.Line]) ? $this.SourceLines[$map.File][$map.Line - 1] : "<nullllll>")"
		# Write-Host "Source: $($this.SourceLines[$invocationFile]?[$invocationLine - 1] ?? "<nullllll>")"

		$seg = $this.Segments.Current
		$line = [AssemblyLine]::new()
		$line.segmentName = $seg.Name
		$line.addr = $seg.PC
		$line.relOffset = $seg.relativePC
		$line.kind = $kind
		$line.bytes = $bytes
		$line.lineNumber = $invocationLine
		$line.charPosition = $invocationColumn
		$line.asmLineText = $this.SourceLines[$invocationFile]?[$invocationLine - 1] ?? "<null>"
		$line.psLineText = "<no psSourceLine>"
		$line.fileName = $invocationFile
		$this.assembly.Add($line)
		$this.Segments.Emit($bytes)
	}


	[void]OpAdd([byte]$OpCode, [string]$invocationFile, [int]$invocationLine, [int]$invocationColumn) {
		$this.AddLine(@($OpCode), 'code', $invocationFile, $invocationLine, $invocationColumn)
	}


	[void]OpAdd([byte]$OpCode, [byte]$Operand, [string]$invocationFile, [int]$invocationLine, [int]$invocationColumn) {
		$this.AddLine(@($OpCode,$Operand), 'code', $invocationFile, $invocationLine, $invocationColumn)
	}


	[void]OpAdd([byte]$OpCode, [UInt16]$Operand, [string]$invocationFile, [int]$invocationLine, [int]$invocationColumn) {
		# What _loByte and _hiByte give, without calling them
		$this.AddLine(@($OpCode, [byte]($Operand -band 0xff), [byte]($Operand -shr 8)), 'code', $invocationFile, $invocationLine, $invocationColumn)
	}


	[void]DataAdd([byte[]]$data, [string]$invocationFile, [int]$invocationLine, [int]$invocationColumn) {
		$this.AddLine($data, 'data', $invocationFile, $invocationLine, $invocationColumn)
	}


	[void]DataAdd([UInt16[]]$data, [string]$invocationFile, [int]$invocationLine, [int]$invocationColumn) {
		$this.AddLine([byte[]]($data | ForEach-Object{_loByte $_;_hiByte $_}), 'data', $invocationFile, $invocationLine, $invocationColumn)
	}


	[void]Parse() {
		$this.parser = [SemanticParser]::new()
		$this.parser.Init()
		$this.parser.Run($this.FileStack)
		$this.FinishParse()
	}


	# Keeps what the parser produced; after a parse error too, for analysis
	hidden [void] FinishParse() {
		$this.BuildSourceLines()
		$this.FileStack.Dispose()
		$this.psSource = $this.parser.outTokens.value -join ''
		$this.scopes = $this.parser.scopeManager.scopes
		$this.symbolManager = $this.parser.symbolManager
		$this.symbolManager.CurrentPass = $this.CurrentPass
		$this.symbolManager.scopes = $this.scopes
	}


	[void]Assemble() {
		$success=$false
		$bin=[System.Collections.Generic.List[byte]]::new()

		for ($i=1; $i -le $this.MaxPasses -and $success -ne $true; $i++) {
			$this.CurrentPass = $i
			$this.symbolManager.CurrentPass = $i
			if(-not $this.NoHostOutput) {
				Write-Host "Pass $($i)..." -NoNewline
			}
			$this.assembly.Clear()
			$this.Segments.Reset()
			$error.Clear()
			$psError=$null
			$psWarnings=$null
			$this.passWarnings.Clear()
			$this.passErrors.Clear()

			try {
				$sb = [ScriptBlock]::Create(($this.psSource | out-string))
			} catch {
				$_.Exception.Data['PSASM.Generated'] = $true
				if(-not $this.NoHostOutput) {
					Write-Host " FAILED!"
					# Write-Host "Error in parsing generated PowerShell source code!"
				}
				throw
			}

			try {
				# Warnings are collected (and reported once, from the last pass) instead of written to the host.
				# Write-Warning in the source goes to AddWarning; this catches warnings from anything else.
				$WarningPreference = 'SilentlyContinue'
				Invoke-Command -ScriptBlock $sb -ErrorAction Stop -ErrorVariable psError -WarningVariable psWarnings #-NoNewScope
			} catch {
				# Raised while running the generated code: its position there maps back to the source
				$_.Exception.Data['PSASM.Generated'] = $true
				if ($psError) {
					if(-not $this.NoHostOutput) {
						Write-Host " FAILED!"
						# Write-Host "Error in executing generated PowerShell source code!"
					}
				}
				throw
			}

			### Solve segment layout
			$this.Segments.SolveLayout()

			### Build binary - BuildBinary() must be run to populate Segments.LowestAddress
			$binaryData = $this.Segments.BuildBinary()
			$this.loadAddress = $this.Segments.LowestAddress
			$bin.Clear()
			$bin.Add(([byte]($this.loadAddress -band 255)))
			$bin.Add(([byte](($this.loadAddress -shr 8) -band 255)))
			$bin.AddRange($binaryData)

			$oldHash = $this.binaryHash
			$this.binaryHash = [System.BitConverter]::ToString([System.Security.Cryptography.SHA256CryptoServiceProvider]::new().ComputeHash($bin)) -replace '-',''
			if(-not $this.NoHostOutput) {
				# Write-Host (" OK! - Hash: {0}" -f $this.binaryHash)
				Write-Host " OK!"
			}
			if ($this.binaryHash -eq $oldHash) {
				# if ($this.symbolManager.Symbols.Values.Values.Resolved -contains $false) {
					# $s = "'" + (($this.symbolManager.Symbols.Values.Values.Where({!$_.Resolved})).Name -join "', '") + "'"
					# throw [System.Exception]::new("Unable to resolve symbols: $s")
					# Write-Warning -Message "Unresolved symbols defined: $s"
					# break
				# }
				$this.binary = $bin.ToArray()
				$success = $true
				$this.Warnings.Clear()
				$this.Warnings.AddRange($this.passWarnings)
				foreach ($w in $psWarnings) {
					$this.Warnings.Add($this.ToDiagnostic($w.Message, $null, $w.InvocationInfo, $null, 'warning'))
				}
				if ($this.passErrors.Count -gt 0) {
					$this.binary = $null
					$ex = [System.Exception]::new($this.passErrors[0].ToString())
					$ex.Data['PSASM.Diagnostics'] = $this.passErrors.ToArray()
					throw $ex
				}
			}
		}

		if (!$success) {
			throw [System.Exception]::new("Maximum number of passes exceeded: $($this.MaxPasses)")
		}
	}


	[AssemblyResult]ToResult() {
		$info = [AssemblyResult]::new()
		$info.LoadAddress  = $this.loadAddress
		$info.Scopes       = $this.parser?.scopeManager?.GetScopeTable()
		$info.Symbols      = $this.symbolManager?.GetSymbolTable()
		$info.SymbolsFull  = $this.symbolManager?.GetFullSymbolTable()
		$info.PSSource     = $this.PSSource
		$info.Segments     = $this.Segments?.Segments
		$info.SegmentInfo  = $this.Segments?.DumpSegments()
		$info.Assembly     = $this.Assembly
		$info.AssemblyList = $this.ListAssembly()
		$info.Binary       = $this.Binary
		$info.BinaryList   = $this.HexDump()
		$info.BinaryHash   = $this.BinaryHash
		$info.Tokens	   = $this.parser?.inTokens
		$info.DebugInfo    = $this.binary ? $this.ToDebugInfo() : $null
		return $info
	}


	###
	### Analysis: what the source defines and uses, for editors. Writes no files and tolerates errors.
	###
	[System.Collections.Specialized.OrderedDictionary] Analyze() {
		$this.NoHostOutput = $true
		$errors = [System.Collections.Generic.List[Diagnostic]]::new()
		$this.parser = [SemanticParser]::new()
		$this.parser.Init()
		$parsed = $false
		try {
			$this.parser.Run($this.FileStack)
			$parsed = $true
		} catch {
			$errors.Add($this.ToDiagnostic($_))
		}
		$this.FinishParse()

		# Assembling gives the symbols their values
		$assembled = $false
		if ($parsed) {
			try {
				$this.Assemble()
				$assembled = $true
			} catch {
				$errors.AddRange([Diagnostic[]]$this.ToDiagnostics($_))
			}
		}

		$sm = $this.symbolManager
		# Pass 0 holds the declarations; it is missing if parsing stopped before them
		$declared = if ($sm.Symbols.Count -gt 0 -and $sm.Symbols[0]) { $sm.Symbols[0] } else { @{} }
		$symbols = foreach ($scopeId in @($declared.Keys)) {
			foreach ($name in @($declared[$scopeId].Keys)) {
				$entries = $declared[$scopeId][$name]
				for ($instance = 0; $instance -lt $entries.Count; $instance++) {
					$sym = $entries[$instance]
					$value = $null
					if ($sym.Type -in [SymbolType]::Label, [SymbolType]::AnonymousLabel, [SymbolType]::Constant, [SymbolType]::Variable) {
						# The last pass, or the one before it if assembling stopped partway
						foreach ($pass in $this.CurrentPass, ($this.CurrentPass - 1)) {
							$entry = if ($pass -gt 0) { $sm.Symbols[$pass]?[$scopeId]?[$name]?[$instance] }
							if ($null -ne $entry.Value) { $value = $entry.Value; break }
						}
						# Only plain numbers and text make sense to an editor
						if (-not ($value -is [string] -or ($value -is [ValueType] -and $value -isnot [enum] -and $value -isnot [bool]))) { $value = $null }
					}
					$entry = [ordered]@{
						key      = "${scopeId}:$name"
						name     = $name
						fqName   = $sm.GetFullyQualifiedName($name, [int]$scopeId)
						type     = "$($sym.Type)"
						scope    = [int]$scopeId
						instance = $instance
						file     = $sym.Filename
						line     = $sym.Line
						column   = $sym.Column
						length   = $name.Length
						value    = $value
						detail   = "$($this.SourceLines[$sym.Filename]?[$sym.Line - 1])".Trim()
					}
					if ($sym.Type -eq [SymbolType]::Macro) {
						$macro = $this.parser.Macros | Where-Object { $_.Name -eq $name -and $_.ScopeID -eq [int]$scopeId } | Select-Object -First 1
						$entry.parameters = @($macro.Parameters | Where-Object { $_ })
					}
					$entry
				}
			}
		}

		$references = foreach ($ref in $this.parser.References) {
			$target = $sm.ResolveNameAndScope($ref.Name, $ref.ScopeId)
			# A call to a PowerShell function the source defines, not an undefined symbol
			if (-not $target.Resolved -and $this.parser.FunctionNames.Contains($ref.Name)) { continue }
			[ordered]@{
				name   = $ref.Name
				kind   = $ref.Kind
				file   = $ref.Filename
				line   = $ref.Line
				column = $ref.Column
				length = $ref.Length
				scope  = $ref.ScopeId
				target = $target.Resolved ? "$($target.ScopeId):$($target.Name)" : $null
			}
		}

		$scopeManager = $this.parser.scopeManager
		$scopeList = foreach ($scope in $scopeManager.scopes) {
			[ordered]@{
				id          = $scope.Id
				name        = $scope.Name
				fqName      = $scopeManager.GetFullyQualifiedName($scope)
				parentId    = $scope.ParentId
				file        = $scope.Filename
				startLine   = $scope.StartLine
				startColumn = $scope.StartColumn
				endLine     = $scope.EndLine
				endColumn   = $scope.EndColumn
			}
		}

		# What each source line assembled to; only once assembly finished, as a partial pass is misleading
		$lines = if ($assembled) {
			foreach ($line in $this.assembly) {
				$bytes = $line.bytes
				[ordered]@{
					file   = $line.fileName
					line   = $line.lineNumber
					column = $line.charPosition
					addr   = $this.Segments.ResolveRunAddress($line.segmentName, $line.relOffset)
					size   = $bytes.Count
					kind   = $line.kind
					# The first 8 bytes, in hex
					bytes  = ($bytes | Select-Object -First 8 | ForEach-Object { '{0:x2}' -f $_ }) -join ' '
				}
			}
		}

		return [ordered]@{
			format     = 'psasm-analysis'
			version    = 1
			parsed     = $parsed
			assembled  = $assembled
			files      = @($this.FileStack.AllContexts.FilePath | Select-Object -Unique)
			symbols    = @($symbols)
			references = @($references)
			scopes     = @($scopeList)
			lines      = @($lines)
			errors     = @($errors)
			warnings   = @($this.Warnings)
		}
	}


	###
	### Diagnostics: errors and warnings located in the source
	###

	# Reports value as an error if it is outside min..max, once the passes have settled (early passes see
	# placeholders for symbols not known yet). what describes the problem, e.g. "does not fit in a byte".
	[void] CheckRange([object]$value, [long]$min, [long]$max, [string]$what, [string]$file, [int]$line, [int]$column) {
		# In a list like 1, 2, -3 PowerShell passes -3 as text
		$number = 0L
		if ($value -is [string] -and [long]::TryParse($value, [ref]$number)) {
			$value = $number
		}
		if ($value -isnot [ValueType] -or $value -is [bool] -or ($value -ge $min -and $value -le $max)) {
			return
		}
		$d = [Diagnostic]::new('error', ($what -f [Assembler]::FormatValue($value)))
		$d.File = $file
		$d.Line = $line
		$d.Column = $column
		$this.MeasureToken($d, $null)
		$this.passErrors.Add($d)
	}

	# 300 ($12C); negative values in decimal only
	static [string] FormatValue([object]$value) {
		if ($value -is [double] -or $value -is [float] -or $value -is [decimal]) {
			if ($value -ne [Math]::Floor($value)) { return "$value" }
		}
		$n = [long]$value
		return $n -lt 0 ? "$n" : ('{0} (${1:X})' -f $n, $n)
	}

	# The errors that stopped parsing or assembly: the ones the last pass collected, or the one thrown
	[Diagnostic[]] ToDiagnostics([System.Management.Automation.ErrorRecord]$err) {
		$collected = $err.Exception.Data['PSASM.Diagnostics']
		if ($collected) {
			return $collected
		}
		return @($this.ToDiagnostic($err))
	}

	# The error that stopped parsing or assembly, located in the source where possible
	[Diagnostic] ToDiagnostic([System.Management.Automation.ErrorRecord]$err) {
		$ex = $err.Exception
		# "Exception calling 'X' with N argument(s)" wraps the real error
		while ($ex -is [System.Management.Automation.MethodInvocationException] -and $ex.InnerException) {
			$ex = $ex.InnerException
		}
		if (-not $err.Exception.Data['PSASM.Generated']) {
			# Not from the generated code (e.g. segment layout): only a location in the message counts
			return $this.ToDiagnostic($ex.Message, $null, $null, $null, 'error')
		}
		$inv = $err.InvocationInfo
		if ($ex -is [System.Management.Automation.IContainsErrorRecord] -and $ex.ErrorRecord.InvocationInfo) {
			$inv = $ex.ErrorRecord.InvocationInfo
		}
		return $this.ToDiagnostic($ex.Message, $ex, $inv, $err.ScriptStackTrace, 'error')
	}

	[Diagnostic] ToDiagnostic([string]$message, [Exception]$ex, [System.Management.Automation.InvocationInfo]$inv, [string]$stackTrace, [string]$severity) {
		$d = [Diagnostic]::new($severity, $message.Trim())

		# A syntax error in the generated PowerShell (e.g. bad macro arguments)
		if ($ex -is [System.Management.Automation.ParseException] -and $ex.Errors) {
			$parseError = $ex.Errors[0]
			$d.Message = $parseError.Message
			$this.LocateGenerated($d, $parseError.Extent.StartLineNumber, $parseError.Extent.StartScriptPosition.Line, $parseError.Extent.Text)
			return $d
		}

		# Errors thrown by the assembler say where: "... at line 3, column 5 in 'file'" (the file is optional)
		if ($d.Message -match "^(?<text>.*?)\s+at line (?<line>\d+), column (?<column>\d+)(?: in '(?<file>.*)')?\s*$") {
			$d.Message = $Matches.text
			$d.Line = [int]$Matches.line
			$d.Column = [int]$Matches.column
			$d.File = $Matches.file
			$this.MeasureToken($d, $null)
			return $d
		}

		# Errors raised while running the generated PowerShell: where it ran, mapped back to the source
		$token = $null
		if ($ex -is [System.Management.Automation.CommandNotFoundException] -and $ex.CommandName) {
			$token = $ex.CommandName
			$d.Message = $this.DescribeUnknownCommand($ex.CommandName, $inv)
		}
		if ($inv -and -not $inv.ScriptName -and $inv.ScriptLineNumber -gt 0) {
			$this.LocateGenerated($d, $inv.ScriptLineNumber, $inv.Line, $token)
		} elseif ($stackTrace -match '<No file>: line (\d+)') {
			# Thrown inside a PSASM function called from the generated code: the generated line that called it
			$this.LocateGenerated($d, [int]$Matches[1], $null, $token)
		}
		return $d
	}

	# A warning from the source's PowerShell (see Write-Warning), located where it was written
	[void] AddWarning([string]$message, [System.Management.Automation.InvocationInfo]$inv) {
		$this.passWarnings.Add($this.ToDiagnostic($message, $null, $inv, $null, 'warning'))
	}

	# A name PowerShell couldn't run: an unknown instruction or directive where a statement starts, otherwise an undefined symbol
	hidden [string] DescribeUnknownCommand([string]$name, [System.Management.Automation.InvocationInfo]$inv) {
		$statement = if ($inv -and $inv.Line) { $inv.Line.Substring(0, [Math]::Max(0, [Math]::Min($inv.Line.Length, $inv.OffsetInLine - 1))) } else { '' }
		if ($statement.Trim() -eq '') {
			return "Unknown instruction or directive '$name'"
		}
		return "Undefined symbol '$name'"
	}

	# Sets the source location of a diagnostic from a line of the generated PowerShell
	hidden [void] LocateGenerated([Diagnostic]$d, [int]$generatedLine, [string]$generatedText, [string]$token) {
		if (-not $generatedText -and $this.psSource) {
			$generatedText = ($this.psSource -split "`n")[$generatedLine - 1]
		}
		# Statements carry their source position as parameters
		if ($generatedText -match "-InvocationFile '(?<file>(?:[^']|'')*)' -InvocationLine (?<line>\d+) -InvocationColumn (?<column>\d+)") {
			$d.File = $Matches.file -replace "''", "'"
			$d.Line = [int]$Matches.line
			$d.Column = [int]$Matches.column
		} elseif ($this.parser -and $this.parser.LineMap.ContainsKey($generatedLine)) {
			$map = $this.parser.LineMap[$generatedLine]
			$d.File = $map.File
			$d.Line = $map.Line
			$d.Column = 1
		} else {
			return
		}
		$this.MeasureToken($d, $token)
	}

	# Narrows a diagnostic to the token it is about, or to the rest of the source line
	hidden [void] MeasureToken([Diagnostic]$d, [string]$token) {
		if ($d.File -and -not $this.SourceLines.ContainsKey($d.File)) {
			# An error while parsing comes before the source lines are kept
			$this.BuildSourceLines()
		}
		$source = if ($d.File -and $this.SourceLines.ContainsKey($d.File)) { $this.SourceLines[$d.File][$d.Line - 1] } else { $null }
		if (-not $source) {
			return
		}
		if ($token) {
			$pattern = '(?<![\w.])' + [regex]::Escape($token) + '(?![\w])'
			$m = [regex]::new($pattern, 'IgnoreCase').Match($source, [Math]::Min($source.Length, [Math]::Max(0, $d.Column - 1)))
			if (-not $m.Success) {
				$m = [regex]::new($pattern, 'IgnoreCase').Match($source)
			}
			if ($m.Success) {
				$d.Column = $m.Index + 1
				$d.Length = $m.Length
				return
			}
		}
		# The statement from its column to the end of the line, without a trailing comment
		$rest = $source.Substring([Math]::Min($source.Length, [Math]::Max(0, $d.Column - 1)))
		$rest = ($rest -replace '\s*(;|//).*$', '').TrimEnd()
		$d.Length = [Math]::Max(1, $rest.Length)
	}


	###
	### Debug info (format 'psasm-debuginfo', see docs/debuginfo.schema.json)
	###
	[System.Collections.Specialized.OrderedDictionary]ToDebugInfo() {

		# files: de-duplicated by path, every other section refers to these ids
		$files   = [System.Collections.Generic.List[object]]::new()
		$fileIds = @{}
		$getFileId = {
			param([string]$path)
			if (-not $path) { return $null }
			if (-not $fileIds.ContainsKey($path)) {
				$fileIds[$path] = $files.Count
				$files.Add([ordered]@{
					id      = $files.Count
					path    = $path
					virtual = -not (Test-Path -LiteralPath $path -PathType Leaf)
				})
			}
			return $fileIds[$path]
		}
		foreach ($ctx in $this.FileStack.AllContexts) {
			$null = & $getFileId $ctx.FilePath
		}

		$orderedSegments = @($this.Segments.Segments.Values | Sort-Object -Property realStart, Order)
		$segmentList = foreach ($seg in $orderedSegments) {
			[ordered]@{
				name     = $seg.Name
				start    = $seg.realStart
				end      = $seg.realEnd
				runStart = $seg.RunAddress -ge 0 ? $seg.RunAddress : $seg.realStart
				virtual  = $seg.Virtual
			}
		}

		$segOrder = @{}
		for ($i = 0; $i -lt $orderedSegments.Count; $i++) { $segOrder[$orderedSegments[$i].Name] = $i }

		$lines = foreach ($line in $this.assembly) {
			[ordered]@{
				addr = $this.Segments.ResolveRunAddress($line.segmentName, $line.relOffset)
				load = $this.Segments.ResolveLoadAddress($line.segmentName, $line.relOffset)
				size = $line.bytes.Count
				file = & $getFileId $line.fileName
				line = $line.lineNumber
				col  = $line.charPosition
				seg  = $line.segmentName
				kind = $line.kind
			}
		}
		$lines = @($lines | Sort-Object -Property @{Expression = { $segOrder[$_.seg] }}, @{Expression = { $_.addr }})

		$symbols = foreach ($sym in $this.symbolManager.GetSymbolTable()) {
			$value = $sym.Value
			$entry = [ordered]@{
				name     = $sym.Name
				fqName   = $sym.FQName
				type     = "$($sym.Type)"
				scope    = [int]$sym.Scope
				instance = $sym.Instance
				value    = $null
				width    = $sym.Width
				file     = & $getFileId $sym.Filename
				line     = $sym.Line
				col      = $sym.Column
			}
			if ($value -is [ValueType] -and $value -isnot [bool]) {
				$entry.value = [long]$value
			} elseif ($null -ne $value) {
				$text = "$value"
				$entry.valueText = $text.Length -gt 200 ? $text.Substring(0, 200) + '...' : $text
			}
			$entry
		}

		return [ordered]@{
			format    = 'psasm-debuginfo'
			version   = 1
			assembler = [ordered]@{ version = $script:ModuleFullVersion }
			build     = [ordered]@{
				outFile     = $null
				binaryHash  = $this.binaryHash
				loadAddress = [int]$this.loadAddress
			}
			files     = @($files)
			segments  = @($segmentList)
			lines     = $lines
			symbols   = @($symbols)
		}
	}


	###
	### Assembly Lister
	###
	[string]ListAssemblyOld() {
		$sb = [System.Text.StringBuilder]::new(1024)
		$sbl = [System.Text.StringBuilder]::new(64)

		$currentDir = $this.FileStack.AllContexts[0].FilePath
		if (Test-Path $currentDir) {
			$currentDir = Split-Path $currentDir -Parent
		} else {
			$currentDir = (Get-Location).ProviderPath
		}

		#
		# Build label lookup by address.
		#
		$labels = @{}
		foreach ($symbol in $this.symbolManager?.GetSymbolTable()) {
			if ($symbol.Type -ne [SymbolType]::Label -and
				$symbol.Type -ne [SymbolType]::AnonymousLabel) {
				continue
			}

			[int]$address = 0
			if (-not [int]::TryParse([string]$symbol.Value, [ref]$address)) {
				continue
			}

			if (-not $labels.ContainsKey($address)) {
				$labels[$address] = [System.Collections.Generic.List[string]]::new()
			}

			$name = if ($symbol.Type -eq [SymbolType]::AnonymousLabel) { '' } else { $symbol.Name }
			$labels[$address].Add($name)
		}

		# Segments are ordered by their calculated start address.
		$segs = @($this.Segments.Segments.Values | Sort-Object realStart)

		foreach ($segment in $segs) {
			# All assembly entries belonging to this segment, ordered by address.
			$asm = @($this.assembly | Where-Object { $_.segmentName -eq $segment.Name } | Sort-Object addr)

			# Segment header
			if ($sb.Length -gt 0) {
				[void]$sb.AppendLine()
			}

			[void]$sb.AppendFormat("### Segment: `"{0}`"  Start: `${1:x4}  Size: {2}", $segment.Name, $segment.realStart, $segment.realSize)
			[void]$sb.AppendLine()

			# Empty / virtual segment
			if ($asm.Count -eq 0 -or $segment.Virtual) {
				[void]$sb.AppendLine("<no output>")
				continue
			}

			$currentFile = $null

			foreach ($line in $asm) {
				# Display file whenever it changes
				if ($line.fileName -ne $currentFile) {
					$displayFile = if (Test-Path $line.fileName) {
						Resolve-Path $line.fileName -Relative -RelativeBasePath $currentDir
					} else {
						$line.fileName
					}

					[void]$sb.AppendFormat("[File: `"{0}`"]", $displayFile)
					[void]$sb.AppendLine()

					$currentFile = $line.fileName
				}

				$ln = $line.lineNumber
				$d = $line.asmLineText -replace '^\s*(?:(?:[a-z_][a-z0-9_]*)?:(?![:+-])\s*)+', ''
				$d = $d.Trim()

				# Find label(s) at this address
				$label = if ($labels.ContainsKey([int]$line.addr)) {
					(@($labels[[int]$line.addr]).Where({ $_ }) -join ',') + ':'
				} else {
					''
				}

				#
				# Output the data in 16-byte lines. The source information
				# is only displayed on the first line.
				#
				for ($offset = 0; $offset -lt $line.bytes.Count; $offset += 16) {
					$count = [Math]::Min(16, $line.bytes.Count - $offset)

					$sbl.Clear()
					for ($i = 0; $i -lt $count; $i++) {
						[void]$sbl.AppendFormat("{0:x2} ", $line.bytes[$offset + $i])
					}

					$address = $line.addr + $offset

					if ($offset -eq 0) {
						[void]$sb.AppendFormat("`${0:x4}: {1,-15} Ln: {2,-4} - {3,-10} {4}", $address,$sbl.ToString(), $ln, $label, $d)
					} else {
						[void]$sb.AppendFormat("`${0:x4}: {1}", $address, $sbl.ToString())
					}
					[void]$sb.AppendLine()
				}
			}
		}
		return $sb.ToString()
	}

	###
	### Assembly Lister
	###
	[string]ListAssembly() {
		$sb = [System.Text.StringBuilder]::new(1024)

		$currentDir = $this.FileStack.AllContexts[0].FilePath
		if (Test-Path $currentDir) {
			$currentDir = Split-Path $currentDir -Parent
		}
		else {
			$currentDir = (Get-Location).ProviderPath
		}

		#
		# Build label lookup by address.
		#
		$labels = @{}
		foreach ($symbol in $this.symbolManager?.GetSymbolTable()) {
			if ($symbol.Type -ne [SymbolType]::Label -and
				$symbol.Type -ne [SymbolType]::AnonymousLabel) {
				continue
			}

			[int]$address = 0
			if (-not [int]::TryParse([string]$symbol.Value, [ref]$address)) {
				continue
			}

			if (-not $labels.ContainsKey($address)) {
				$labels[$address] = [System.Collections.Generic.List[string]]::new()
			}

			$name = if ($symbol.Type -eq [SymbolType]::AnonymousLabel) { '' } else { $symbol.Name }
			$labels[$address].Add($name)
		}

		# Segments are ordered by their calculated start address.
		$segs = @(
			$this.Segments.Segments.Values |
				Sort-Object realStart
		)

		$displayFiles = [hashtable]::new([System.StringComparer]::Ordinal)

		# The assembly entries by segment, in order (once, rather than a Where-Object over all of them per segment)
		$bySegment = @{}
		foreach ($line in $this.assembly) {
			$list = $bySegment[$line.segmentName]
			if ($null -eq $list) {
				$list = [System.Collections.Generic.List[object]]::new()
				$bySegment[$line.segmentName] = $list
			}
			$list.Add($line)
		}

		foreach ($segment in $segs) {

			# All assembly entries belonging to this segment, ordered by address.
			$asm = @(
				$bySegment[$segment.Name] |
					Sort-Object addr
			)

			# Segment header
			if ($sb.Length -gt 0) {
				[void]$sb.AppendLine()
			}

			[void]$sb.AppendFormat(
				"### Segment: `"{0}`"  Start: `${1:x4}  Size: {2}",
				$segment.Name,
				$segment.realStart,
				$segment.realSize
			)
			[void]$sb.AppendLine()

			# Empty / virtual segment
			if ($asm.Count -eq 0 -or $segment.Virtual) {
				[void]$sb.AppendLine("<no output>")
				continue
			}

			$currentFile = $null

			foreach ($line in $asm) {

				# Display file whenever it changes
				if ($line.fileName -ne $currentFile) {

					# Worked out once per file
					$displayFile = $displayFiles[$line.fileName]
					if ($null -eq $displayFile) {
						$displayFile = if (Test-Path $line.fileName) {
							Resolve-Path $line.fileName -Relative -RelativeBasePath $currentDir
						}
						else {
							$line.fileName
						}
						$displayFiles[$line.fileName] = $displayFile
					}

					[void]$sb.AppendFormat("[File: `"{0}`"]", $displayFile)
					[void]$sb.AppendLine()

					$currentFile = $line.fileName
				}

				$ln = $line.lineNumber
				$d = $line.asmLineText -replace '^\s*(?:(?:[a-z_][a-z0-9_]*)?:(?![:+-])\s*)+', ''
				$d = $d.Trim()

				# Find label(s) at this address
				$label = if ($labels.ContainsKey([int]$line.addr)) {
					(@($labels[[int]$line.addr]).Where({ $_ }) -join ',') + ':'
				}
				else {
					''
				}

				#
				# Output the data in 16-byte lines. The source information
				# is only displayed on the first line.
				#
				for ($offset = 0; $offset -lt $line.bytes.Count; $offset += 16) {

					$count = [Math]::Min(16, $line.bytes.Count - $offset)

					# "{0:x2} " for each byte, a line at a time
					$hex = [System.BitConverter]::ToString($line.bytes, $offset, $count).Replace('-', ' ').ToLowerInvariant() + ' '

					$address = $line.addr + $offset

					if ($offset -eq 0) {
						[void]$sb.AppendFormat(
							"`${0:x4}: {1,-15} Ln: {2,-4} - {3,-10} {4}",
							$address,
							$hex,
							$ln,
							$label,
							$d
						)
					}
					else {
						[void]$sb.AppendFormat(
							"`${0:x4}: {1}",
							$address,
							$hex
						)
					}

					[void]$sb.AppendLine()
				}
			}
		}

		return $sb.ToString()
	}

	###
	### Binary Hex Dumper - Yes, I forgot PS has a Format-Hex command, but mine is neater ;-)
	###
	[string]HexDump() {
		# A line at a time rather than a byte at a time: each call to a .NET method costs more than the work it does
		$sb = [System.Text.StringBuilder]::new(1024)
		$bin = $this.binary
		$n = $bin.Count
		$text = [char[]]::new(16)
		for ($i=0;$i -lt $n; $i+=16) {
			$len = $n - $i -lt 16 ? $n - $i : 16
			# "{0:x2} " for each byte, then three spaces for each byte short of 16
			$hex = ([System.BitConverter]::ToString($bin, $i, $len).Replace('-', ' ').ToLowerInvariant() + ' ').PadRight(48)
			for ($j=0; $j -lt $len; $j++) {
				$b = $bin[$i+$j]
				$text[$j] = ($b -ge 32 -and $b -lt 127) ? [char]$b : '.'
			}
			[void]$sb.Append('$').Append($i.ToString('x4')).Append(': ').Append($hex).Append("  '").Append($text, 0, $len).AppendLine("'")
		}
		return $sb.ToString()
	}
}
