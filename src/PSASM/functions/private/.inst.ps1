function .inst {
	[PSASM()] param (
		[Parameter(Mandatory=$true)]
		[Alias("mn")]
		# [ValidateScript({[MOS6502]::OpCodes.$_}, ErrorMessage="Unknown mnemonic: '{0}'")]
		[string]$Mnemonic,

		[Parameter(Mandatory=$true)]
		[Alias("am")]
		# [ValidateScript({[MOS6502]::OpCodes.$Mnemonic.$_}, ErrorMessage="Unknown addressing mode '{0}' for mnemonic")]
		[string]$AddressingMode,

		[Parameter(Mandatory=$false)]
		[Alias("op")]
		[object]$Operand,

		[string]$InvocationFile,
		[int]$InvocationLine,
		[int]$InvocationColumn
	)

	# The instruction's addressing modes, looked up once (this runs for every instruction, in every pass)
	$modes = [MOS6502]::opcodes.$Mnemonic
	if (-not $modes.ContainsKey($AddressingMode)) {
		if ($AddressingMode -eq 'Implied') {
			# No operand (sta, or sta # x where # starts a comment)
			throw "The instruction '$Mnemonic' needs an operand at line $InvocationLine, column $InvocationColumn in '$InvocationFile'"
		}
		throw "Unknown addressing mode '$AddressingMode' for mnemonic '$Mnemonic' at line $InvocationLine, column $InvocationColumn in '$InvocationFile'"
	}

	$Operand = $Operand -is [Undefined] ? 0xdeadbea7 : $Operand

	if($Operand -lt 256) {
		switch ($AddressingMode) {
			'Absolute' {
				if ($modes.ZeroPage) {
					$AddressingMode = "ZeroPage"
				}
			}
			'AbsoluteIndexedX' {
				if ($modes.ZeroPageIndexedX) {
					$Addressingmode = 'ZeroPageIndexedX'
				}
			}
			'AbsoluteIndexedY' {
				if ($modes.ZeroPageIndexedY) {
					$Addressingmode = 'ZeroPageIndexedY'
				}
			}
		}
	}

	$size = [MOS6502]::OperandSize.$AddressingMode
	if ($AddressingMode -eq 'Relative') {
		$offset = $Operand - $psasm.Segments.Current.PC - 2
		$psasm.CheckRange($offset, -128, 127, "The branch target is {0} bytes away; a branch reaches -128 to +127 (use jmp)", $InvocationFile, $InvocationLine, $InvocationColumn)
		$Operand = [byte]($offset -band 255)
	} elseif ($AddressingMode -eq 'Immediate') {
		$psasm.CheckRange($Operand, -128, 255, "Value {0} does not fit in a byte (use < or > for its low or high byte)", $InvocationFile, $InvocationLine, $InvocationColumn)
	} elseif ($size -eq 8) {
		$psasm.CheckRange($Operand, 0, 255, "Address {0} is not on the zero page", $InvocationFile, $InvocationLine, $InvocationColumn)
	} elseif ($size -eq 16) {
		$psasm.CheckRange($Operand, 0, 0xffff, "Address {0} is outside `$0000-`$FFFF", $InvocationFile, $InvocationLine, $InvocationColumn)
	}

	$opCode = $modes.$AddressingMode
	if ($size -eq 16) {
		$psasm.OpAdd($opCode, ($Operand -band 0xffff), $InvocationFile, $InvocationLine, $InvocationColumn)
	} elseif ($size -eq 8) {
		$psasm.OpAdd($opCode, [byte]($Operand -band 0xff), $InvocationFile, $InvocationLine, $InvocationColumn)
	} elseif ($size -eq 0) {
		$psasm.OpAdd($opCode, $InvocationFile, $InvocationLine, $InvocationColumn)
	}
}
