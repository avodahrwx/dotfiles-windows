# Global PowerShell rules: every default rule but one.
@{
    ExcludeRules = @(
        # Only Windows PowerShell 5.1 needs a BOM.
        'PSUseBOMForUnicodeEncodedFile'
    )
}
