/* Arch Linux live ISO — Calamares install slideshow */
import QtQuick 2.0;
import calamares.slideshow 1.0;

Presentation {
    id: presentation

    function nextSlide() {
        presentation.goToNextSlide();
    }

    Timer {
        id: advanceTimer
        interval: 7500
        running: presentation.activatedInCalamares
        repeat: true
        onTriggered: nextSlide()
    }

    Slide {
        Image {
            id: hero
            source: "slide.png"
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: -24
            width: Math.min( presentation.width * 0.88, 720 )
            height: Math.min( presentation.height * 0.5, 400 )
            fillMode: Image.PreserveAspectFit
            smooth: true
        }
        Text {
            anchors {
                top: hero.bottom
                topMargin: 12
                horizontalCenter: parent.horizontalCenter
            }
            width: presentation.width * 0.9
            wrapMode: Text.WordWrap
            horizontalAlignment: Text.AlignHCenter
            text: qsTr( "Your Arch Linux system is being installed. Keep it simple, rolling, and cleanly configured." )
        }
    }

    Slide {
        centeredText: qsTr( "Vanilla Arch Linux base ([core], [extra], [multilib]) with your selected kernel, desktop environment or window manager, and GRUB bootloader." )
    }

    Slide {
        centeredText: qsTr( "Includes paru AUR helper, Firefox and Helium browsers, Flatpak with Flathub, zram-generator, and optional openSUSE-style Btrfs snapshots." )
    }

    Slide {
        centeredText: qsTr( "Hybrid UEFI and legacy BIOS GRUB booting — plus LUKS2 full-disk encryption support right from the installer." )
    }

    function onActivate() { presentation.currentSlide = 0; }
    function onLeave() {}
}
