# What Scripts\package-app.ps1 needs to know about LAD beyond its adapter's
# manifest. The keys are described in that script's header.
@{
    Product = 'LAD'
    DisplayName = 'LAD'
    Lower = 'lower.ps1'
    Icon = 'make-icon.ps1'
    Content = 'add-content.ps1'
    # A LAD design is a folder whose name ends in .lad.
    FolderExtensions = @('lad')
    # LAD's Info.plist, in its checkout (Scripts\app-info-plist.ps1).
    InfoPlist = 'Scripts\Info.plist'
}
