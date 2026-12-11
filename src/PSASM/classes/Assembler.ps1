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

		$this.assembly.Add([AssemblyLine]::new(
			$this.Segments.Current.Name,
			$this.Segments.Current.PC,
			$this.Segments.Current.relativePC,
			$kind,
			$bytes,
			$invocationLine,
			$invocationColumn,
			$this.SourceLines[$invocationFile]?[$invocationLine - 1] ?? "<null>",
			"<no psSourceLine>",
			$invocationFile
		))
		$this.Segments.Emit($bytes)
	}


	[void]OpAdd([byte]$OpCode, [string]$invocationFile, [int]$invocationLine, [int]$invocationColumn) {
		$this.AddLine(@($OpCode), 'code', $invocationFile, $invocationLine, $invocationColumn)
	}


	[void]OpAdd([byte]$OpCode, [byte]$Operand, [string]$invocationFile, [int]$invocationLine, [int]$invocationColumn) {
		$this.AddLine(@($OpCode,$Operand), 'code', $invocationFile, $invocationLine, $invocationColumn)
	}


	[void]OpAdd([byte]$OpCode, [UInt16]$Operand, [string]$invocationFile, [int]$invocationLine, [int]$invocationColumn) {
		$this.AddLine(@($OpCode,(_loByte $Operand),(_hiByte $Operand)), 'code', $invocationFile, $invocationLine, $invocationColumn)
	}


	[void]DataAdd([byte[]]$data, [string]$invocationFile, [int]$invocationLine, [int]$invocationColumn) {
		$this.AddLine($data, 'data', $invocationFile, $invocationLine, $invocationColumn)
	}


	[void]DataAdd([UInt16[]]$data, [string]$invocationFile, [int]$invocationLine, [int]$invocationColumn) {
		$this.AddLine([byte[]]($data | ForEach-Object{_loByte $_;_hiByte $_}), 'data', $invocationFile, $invocationLine, $invocationColumn)
	}


	[void]Parse() {
		$this.parser = [SemanticParser]::new($this.FileStack)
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

			try {
				$sb = [ScriptBlock]::Create(($this.psSource | out-string))
			} catch {
				if(-not $this.NoHostOutput) {
					Write-Host " FAILED!"
					# Write-Host "Error in parsing generated PowerShell source code!"
				}
				throw
			}

			try {
				Invoke-Command -ScriptBlock $sb -ErrorAction Stop -ErrorVariable psError #-NoNewScope
			} catch {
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
				$d = $line.asmLineText -replace '\b[a-z_][a-z0-9_]*:|:(?![+-])', ''
				$d = $d.Trim()

				# Find label(s) at this address
				$label = if ($labels.ContainsKey([int]$line.addr)) {
					($labels[[int]$line.addr] -join ',') + ':'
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
		$sbl = [System.Text.StringBuilder]::new(64)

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

		foreach ($segment in $segs) {

			# All assembly entries belonging to this segment, ordered by address.
			$asm = @(
				$this.assembly |
					Where-Object { $_.segmentName -eq $segment.Name } |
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

					$displayFile = if (Test-Path $line.fileName) {
						Resolve-Path $line.fileName -Relative -RelativeBasePath $currentDir
					}
					else {
						$line.fileName
					}

					[void]$sb.AppendFormat("[File: `"{0}`"]", $displayFile)
					[void]$sb.AppendLine()

					$currentFile = $line.fileName
				}

				$ln = $line.lineNumber
				$d = $line.asmLineText -replace '\b[a-z_][a-z0-9_]*:|:(?![+-])', ''
				$d = $d.Trim()

				# Find label(s) at this address
				$label = if ($labels.ContainsKey([int]$line.addr)) {
					($labels[[int]$line.addr] -join ',') + ':'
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

					$sbl.Clear()
					for ($i = 0; $i -lt $count; $i++) {
						[void]$sbl.AppendFormat(
							"{0:x2} ",
							$line.bytes[$offset + $i]
						)
					}

					$address = $line.addr + $offset

					if ($offset -eq 0) {
						[void]$sb.AppendFormat(
							"`${0:x4}: {1,-15} Ln: {2,-4} - {3,-10} {4}",
							$address,
							$sbl.ToString(),
							$ln,
							$label,
							$d
						)
					}
					else {
						[void]$sb.AppendFormat(
							"`${0:x4}: {1}",
							$address,
							$sbl.ToString()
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
		$sb = [System.Text.StringBuilder]::new(1024)
		for ($i=0;$i -lt $this.binary.count; $i+=16) {
			$sb.AppendFormat("`${0:x4}: ", $i)
			$j=0
			for (; $i+$j -lt $this.binary.count -and $j -lt 16; $j++) {
				$sb.AppendFormat("{0:x2} ", $this.binary[$i+$j])
			}
			while ($j++ -lt 16) {
				$sb.Append("   ")
			}

			$sb.Append("  '")
			for ($j=0; $i+$j -lt $this.binary.count -and $j -lt 16; $j++) {
				$sb.AppendFormat("{0}", ((($this.binary[$i+$j] -ge 32 -and $this.binary[$i+$j] -lt 127)) ? ([char]$this.binary[$i+$j]) : ('.')) )
			}
			$sb.AppendLine("'")
		}
		return $sb.ToString()
	}
}
