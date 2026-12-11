BeforeDiscovery {
	# Every 'code' test program in the main test suite, so the round-trip check covers every layout feature it exercises
	$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'Invoke-Assembler.Tests.ps1'), [ref]$null, [ref]$null)
	$script:programs = foreach ($ht in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true)) {
		foreach ($kv in $ht.KeyValuePairs) {
			if ($kv.Item1.Extent.Text -ne 'code') { continue }
			$expr = $kv.Item2.PipelineElements?[0]?.Expression
			if ($expr -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
				@{ code = $expr.Value }
			}
		}
	}
}

BeforeAll {
	$ModuleName = 'PSASM'

	$SourcePath = Join-Path -Path (Resolve-Path ./src) -ChildPath $ModuleName
	$ModulePath = (Resolve-Path(Join-Path -Path $SourcePath -ChildPath "$ModuleName.psm1")).Path
	Import-Module -Name $ModulePath -ErrorAction Stop -Force

	$SchemaFile = Join-Path $PSScriptRoot '..' 'docs' 'debuginfo.schema.json'

	# Pairs each emitted AssemblyLine with its debug line and checks that
	#  - the debug addr is the PC the code was assembled for
	#  - the bytes in the binary at the debug load address are the bytes that were emitted
	function Assert-DebugInfoRoundTrip($result) {
		$dbg     = $result.DebugInfo
		$virtual = @($dbg.segments.Where({ $_.virtual }).name)
		$paths   = @($dbg.files.path)
		$binary  = $result.Binary

		$emitted = foreach ($a in $result.Assembly) {
			if ($a.segmentName -in $virtual) { continue }
			'{0}|{1}|{2}|{3:x4}|{4}' -f [array]::IndexOf($paths, $a.fileName), $a.lineNumber, $a.charPosition, $a.addr, (($a.bytes | ForEach-Object { '{0:x2}' -f $_ }) -join '')
		}
		$described = foreach ($l in $dbg.lines) {
			if ($l.seg -in $virtual) { continue }
			$offset = $l.load - $dbg.build.loadAddress + 2
			$bytes  = if ($l.size -gt 0) { $binary[$offset..($offset + $l.size - 1)] }
			'{0}|{1}|{2}|{3:x4}|{4}' -f $l.file, $l.line, $l.col, $l.addr, (($bytes | ForEach-Object { '{0:x2}' -f $_ }) -join '')
		}
		@($described | Sort-Object) | Should -Be @($emitted | Sort-Object)
	}
}

Describe 'Debug info' {

	Context 'Round-trip over the main test suite programs' {
		It 'Maps every emitted line back to its bytes: <code>' -ForEach $programs {
			$result = $code | Invoke-Assembler -NoHostOutput
			if (-not $result.Success) {
				Set-ItResult -Skipped -Because 'the program is expected to fail'
				return
			}
			Assert-DebugInfoRoundTrip $result
		}
	}

	Context 'Simple mapping' {
		It 'Maps .org and three instructions to addr, line, size and kind' {
			$result = ".org `$1000`nlda #1`nsta `$d020`n.byte 1,2,3" | Invoke-Assembler -NoHostOutput
			$dbg = $result.DebugInfo

			$dbg.format | Should -Be 'psasm-debuginfo'
			$dbg.version | Should -Be 1
			$dbg.build.binaryHash | Should -Be $result.BinaryHash
			$dbg.build.loadAddress | Should -Be 0x1000

			$dbg.lines.Count | Should -Be 3
			$dbg.lines.addr | Should -Be @(0x1000, 0x1002, 0x1005)
			$dbg.lines.line | Should -Be @(2, 3, 4)
			$dbg.lines.col  | Should -Be @(1, 1, 1)
			$dbg.lines.size | Should -Be @(2, 3, 3)
			$dbg.lines.kind | Should -Be @('code', 'code', 'data')
		}

		It 'Gives labels their final value' {
			$dbg = (".org `$1000`njmp later`nnop`nlater: rts" | Invoke-Assembler -NoHostOutput).DebugInfo
			$sym = $dbg.symbols.Where({ $_.name -eq 'later' })[0]
			$sym.value | Should -Be 0x1004
			$sym.type  | Should -Be 'Label'
			$sym.line  | Should -Be 4
		}

		It 'Maps a line emitted many times by a loop to many addresses' {
			$dbg = (".org `$1000`n.repeat 3 { nop }" | Invoke-Assembler -NoHostOutput).DebugInfo
			$dbg.lines.Count | Should -Be 3
			$dbg.lines.addr | Should -Be @(0x1000, 0x1001, 0x1002)
			($dbg.lines.line | Select-Object -Unique) | Should -Be 2
		}
	}

	Context 'Includes' {
		BeforeAll {
			$inc = Join-Path $TestDrive 'inc.s'
			Set-Content -Path $inc -Value 'nop'
		}

		It 'Lists a file included twice once, and points lines at it' {
			$result = ".org `$1000`n.include '$inc'`n.include '$inc'`nrts" | Invoke-Assembler -NoHostOutput
			$dbg = $result.DebugInfo

			$incFiles = @($dbg.files.Where({ $_.path -eq (Resolve-Path $inc).ProviderPath }))
			$incFiles.Count | Should -Be 1
			$incFiles[0].virtual | Should -BeFalse
			@($dbg.lines.Where({ $_.file -eq $incFiles[0].id })).Count | Should -Be 2
			Assert-DebugInfoRoundTrip $result
		}
	}

	Context 'Segments' {
		It 'Separates run address from load address' {
			$result = '.segment c -Start $1000 -Run $2000; lab: lda lab' | Invoke-Assembler -NoHostOutput
			$dbg = $result.DebugInfo
			$dbg.lines[0].addr | Should -Be 0x2000
			$dbg.lines[0].load | Should -Be 0x1000
			$seg = $dbg.segments.Where({ $_.name -eq 'c' })[0]
			$seg.start    | Should -Be 0x1000
			$seg.runStart | Should -Be 0x2000
			Assert-DebugInfoRoundTrip $result
		}

		It 'Orders lines by segment layout, then address' {
			$code = @'
.segment b -Start $2000
	nop
.segment a -Start $1000
	nop
	nop
'@
			$dbg = ($code | Invoke-Assembler -NoHostOutput).DebugInfo
			$dbg.lines.addr | Should -Be @(0x1000, 0x1001, 0x2000)
		}
	}

	Context 'Files' {
		BeforeAll {
			$src = Join-Path $TestDrive 'prog.s'
			Set-Content -Path $src -Value ".org `$1000`nstart: inc `$d020`njmp start"
		}

		It 'Writes <name>.dbg.json next to the OutFile and validates against the schema' {
			$out = Join-Path $TestDrive 'prog.prg'
			$result = Invoke-Assembler -SourceFile $src -OutFile $out -NoHostOutput
			$dbgFile = Join-Path $TestDrive 'prog.dbg.json'

			$dbgFile | Should -Exist
			Test-Json -Path $dbgFile -SchemaFile $SchemaFile | Should -BeTrue

			$json = Get-Content $dbgFile -Raw | ConvertFrom-Json
			$json.build.outFile | Should -Be (Resolve-Path $out).ProviderPath
			$json.build.binaryHash | Should -Be (Get-FileHash -Algorithm SHA256 -Path $out).Hash
			$json.build.binaryHash | Should -Be $result.BinaryHash
		}

		It 'Writes no file when -DebugInfoFile is empty' {
			$out = Join-Path $TestDrive 'nodbg.prg'
			Invoke-Assembler -SourceFile $src -OutFile $out -DebugInfoFile '' -NoHostOutput | Out-Null
			Join-Path $TestDrive 'nodbg.dbg.json' | Should -Not -Exist
		}

		It 'Writes no file when the assembly fails' {
			$bad = Join-Path $TestDrive 'bad.s'
			Set-Content -Path $bad -Value 'lda undefined_symbol'
			$out = Join-Path $TestDrive 'bad.prg'
			$result = Invoke-Assembler -SourceFile $bad -OutFile $out -NoHostOutput
			$result.Success | Should -BeFalse
			$result.DebugInfo | Should -BeNullOrEmpty
			Join-Path $TestDrive 'bad.dbg.json' | Should -Not -Exist
		}
	}
}
